"""Headless connection, polling, and diagnostic service for v3."""

from math import isfinite
from queue import Empty, Queue
import threading
import time

import obd
from obd_io import OBDConnection
from obd.utils import OBDStatus
from event_sink import AppEvent, EventChannel, EventSink
from pyobd_app.models import (
    ConnectionConfig,
    ConnectionState,
    ConnectionStatus,
    DiagnosticCode,
    FreezeFrameReading,
    MisfireResult,
    ReadinessMonitor,
    SupportedPID,
    TelemetryReading,
    VehicleState,
)


READINESS_MONITORS = (
    ("MISFIRE_MONITORING", "Misfire monitoring"),
    ("FUEL_SYSTEM_MONITORING", "Fuel system"),
    ("COMPONENT_MONITORING", "Comprehensive components"),
    ("CATALYST_MONITORING", "Catalyst"),
    ("HEATED_CATALYST_MONITORING", "Heated catalyst"),
    ("EVAPORATIVE_SYSTEM_MONITORING", "Evaporative system"),
    ("SECONDARY_AIR_SYSTEM_MONITORING", "Secondary air system"),
    ("OXYGEN_SENSOR_MONITORING", "Oxygen sensors"),
    ("OXYGEN_SENSOR_HEATER_MONITORING", "Oxygen sensor heater"),
    ("EGR_VVT_SYSTEM_MONITORING", "EGR/VVT system"),
    ("NMHC_CATALYST_MONITORING", "NMHC catalyst"),
    ("NOX_SCR_AFTERTREATMENT_MONITORING", "NOx/SCR aftertreatment"),
    ("BOOST_PRESSURE_MONITORING", "Boost pressure"),
    ("EXHAUST_GAS_SENSOR_MONITORING", "Exhaust gas sensor"),
    ("PM_FILTER_MONITORING", "Particulate matter filter"),
)

DEFAULT_LIVE_COMMANDS = (
    "ENGINE_LOAD", "COOLANT_TEMP", "SHORT_FUEL_TRIM_1", "LONG_FUEL_TRIM_1",
    "RPM", "SPEED", "INTAKE_TEMP", "MAF", "THROTTLE_POS", "FUEL_LEVEL",
    "BAROMETRIC_PRESSURE", "CONTROL_MODULE_VOLTAGE",
)


class VehicleService:
    def __init__(self, event_sink: EventSink, update_interval=0.08):
        self._event_sink = event_sink
        self._update_interval = update_interval
        self._stop_event = threading.Event()
        self._operations = Queue()
        self._thread = None
        self._connection = None
        self._config = ConnectionConfig()
        self._live_commands = []
        self._poll_commands = []
        self._requested_pids = set()
        self._poll_lock = threading.Lock()
        self._live_index = 0
        self._readings = {}

    @property
    def running(self):
        return bool(self._thread and self._thread.is_alive())

    @property
    def requested_pids(self):
        with self._poll_lock:
            return None if self._requested_pids is None else frozenset(self._requested_pids)

    def start(self, config: ConnectionConfig):
        if self.running:
            return False
        self._config = config
        self._stop_event.clear()
        self._thread = threading.Thread(
            target=self._run,
            name="pyOBD-v3-vehicle",
            daemon=True,
        )
        self._thread.start()
        return True

    def stop(self):
        self._stop_event.set()
        thread = self._thread
        connection = self._connection
        if connection is not None:
            try:
                connection.close()
            except Exception:
                pass
        if thread and thread.is_alive():
            thread.join(timeout=3.0)
        if not thread or not thread.is_alive():
            self._thread = None
        self._publish_connection(ConnectionStatus.DISCONNECTED)
        self._event_sink.publish(AppEvent(EventChannel.VEHICLE_STATE, VehicleState()))
        self._event_sink.publish(AppEvent(EventChannel.SUPPORTED_PIDS, ()))
        self._event_sink.publish(AppEvent(EventChannel.TELEMETRY, ()))
        self._event_sink.publish(AppEvent(EventChannel.DIAGNOSTIC_CODES, ((), {})))
        self._event_sink.publish(AppEvent(EventChannel.READINESS, ((), False)))
        self._event_sink.publish(AppEvent(EventChannel.MISFIRE, ()))
        self._event_sink.publish(AppEvent(EventChannel.FREEZE_FRAME, ()))
        return not thread or not thread.is_alive()

    def request_diagnostics(self):
        self._operations.put("diagnostics")

    def clear_diagnostics(self):
        self._operations.put("clear_diagnostics")

    def request_readiness(self):
        self._operations.put("readiness")

    def request_freeze_frame(self):
        self._operations.put("freeze_frame")

    def request_misfire(self):
        self._operations.put("misfire")

    def set_poll_pids(self, pids=None):
        with self._poll_lock:
            self._requested_pids = None if pids is None else {
                str(pid).upper() for pid in pids if pid
            }
            self._refresh_poll_commands_locked()

    def _refresh_poll_commands_locked(self):
        if self._requested_pids is None:
            self._poll_commands = list(self._live_commands)
        else:
            self._poll_commands = [
                command for command in self._live_commands
                if command.command.decode(errors="ignore").upper()
                in self._requested_pids
            ]
        self._live_index = 0

    def _run(self):
        target = self._config.adapter_target()
        if not target:
            self._publish_connection(ConnectionStatus.FAILED, "Adapter target is required")
            return
        reconnects = 0
        connected_once = False
        while not self._stop_event.is_set():
            self._publish_connection(
                ConnectionStatus.RECONNECTING if connected_once else ConnectionStatus.CONNECTING
            )
            try:
                self._connection = OBDConnection(
                    target,
                    None,
                    self._config.baudrate,
                    self._config.timeout,
                    self._config.retries,
                    self._config.send_mode,
                    attempt_status="Reconnecting" if connected_once else None,
                    event_sink=self._event_sink,
                    cancel_check=self._stop_event.is_set,
                )
                if self._stop_event.is_set():
                    break
                if self._connection.connection.status() not in (
                    "Car Connected", OBDStatus.CAR_CONNECTED
                ):
                    reason = self._connection.failure_reason or "No vehicle connection"
                    self._publish_connection(ConnectionStatus.FAILED, reason)
                    break
                connected_once = True
                reconnects = 0
                self._readings.clear()
                with self._poll_lock:
                    self._live_commands = []
                    self._poll_commands = []
                self._live_index = 0
                self._publish_identity()
                self._discover_supported_pids()
                self._publish_readiness()
                while not self._stop_event.is_set():
                    status = self._connection.connection.status()
                    if status not in ("Car Connected", OBDStatus.CAR_CONNECTED):
                        raise ConnectionError("Vehicle connection lost")
                    self._process_operation()
                    self._poll_next_reading()
                    self._stop_event.wait(self._update_interval)
            except Exception as error:
                if self._stop_event.is_set():
                    break
                reconnects += 1
                self._event_sink.publish(AppEvent(EventChannel.OPERATION_ERROR, str(error)))
                if not connected_once or reconnects > self._config.retries:
                    self._publish_connection(ConnectionStatus.FAILED, str(error))
                    break
                self._publish_connection(ConnectionStatus.RECONNECTING, str(error))
                self._stop_event.wait(1.0)
            finally:
                if self._connection is not None:
                    try:
                        self._connection.close()
                    except Exception:
                        pass
                self._connection = None

    def _publish_connection(self, status, error=""):
        if self._stop_event.is_set() and status != ConnectionStatus.DISCONNECTED:
            return
        connection = getattr(self._connection, "connection", None)
        connected = status == ConnectionStatus.CONNECTED and connection is not None
        disconnected = status == ConnectionStatus.DISCONNECTED
        self._event_sink.publish(AppEvent(EventChannel.CONNECTION_STATE, ConnectionState(
            status=status,
            transport=self._config.transport,
            adapter=(
                "----" if disconnected
                else "Simulated ELM327" if self._config.transport == "Demo"
                else self._config.address or "----"
            ),
            port=(
                "----" if disconnected
                else connection.port_name() if connected
                else self._config.adapter_target() or "----"
            ),
            protocol=(connection.protocol_name() if connected else "----"),
            voltage=self._voltage() if connected else "----",
            error=error,
        )))

    def _publish_identity(self):
        self._publish_connection(ConnectionStatus.CONNECTED)
        vin = "----"
        try:
            value = self._connection.query(obd.commands.VIN).value
            if isinstance(value, bytes):
                value = value.decode(errors="ignore")
            if value:
                vin = str(value)
        except Exception:
            pass
        if self._stop_event.is_set():
            return
        self._event_sink.publish(AppEvent(
            EventChannel.VEHICLE_STATE, VehicleState(vin=vin)
        ))

    def _discover_supported_pids(self):
        commands = []
        supported = []
        excluded = {b"0100", b"0120", b"0140", b"0160", b"0180", b"01A0", b"01C0"}
        for command in obd.commands[1]:
            if not command or command.command in excluded:
                continue
            if self._connection.supports(command):
                commands.append(command)
                supported.append(SupportedPID(
                    command.command.decode(errors="ignore").upper(), command.desc
                ))
        if not commands:
            commands = [getattr(obd.commands, name) for name in DEFAULT_LIVE_COMMANDS]
            supported = [SupportedPID(
                command.command.decode(errors="ignore").upper(), command.desc
            ) for command in commands]
        preferred = [
            getattr(obd.commands, name) for name in DEFAULT_LIVE_COMMANDS
            if getattr(obd.commands, name) in commands
        ]
        remaining = [command for command in commands if command not in preferred]
        with self._poll_lock:
            self._live_commands = preferred + remaining + [obd.commands.ELM_VOLTAGE]
            self._refresh_poll_commands_locked()
        supported.append(SupportedPID("ATRV", "Adapter Voltage"))
        if self._stop_event.is_set():
            return
        self._event_sink.publish(AppEvent(EventChannel.SUPPORTED_PIDS, tuple(supported)))

    def _poll_next_reading(self):
        with self._poll_lock:
            if not self._poll_commands:
                return
            command = self._poll_commands[self._live_index % len(self._poll_commands)]
            self._live_index += 1
        response = self._connection.query(command)
        if self._stop_event.is_set() or response.value is None:
            return
        pid = command.command.decode(errors="ignore").upper()
        magnitude, unit, text = self._format_value(response.value)
        self._readings[pid] = TelemetryReading(
            pid, command.desc, text, unit,
            progress=self._progress(command.name, magnitude),
        )
        self._event_sink.publish(AppEvent(EventChannel.TELEMETRY, (
            self._readings[pid],
        )))

    def _process_operation(self):
        try:
            operation = self._operations.get_nowait()
        except Empty:
            return
        try:
            if operation == "diagnostics":
                self._publish_diagnostics()
            elif operation == "clear_diagnostics":
                self._connection.query(obd.commands.CLEAR_DTC)
                self._publish_diagnostics()
                self._publish_readiness()
            elif operation == "readiness":
                self._publish_readiness()
            elif operation == "freeze_frame":
                self._publish_freeze_frame()
            elif operation == "misfire":
                self._publish_misfire()
        except Exception as error:
            self._event_sink.publish(AppEvent(EventChannel.OPERATION_ERROR, str(error)))

    def _publish_diagnostics(self):
        rows = []
        counts = {}
        for category, command in (
            ("Stored", obd.commands.GET_DTC),
            ("Pending", obd.commands.GET_CURRENT_DTC),
            ("Permanent", obd.commands.GET_PERMANENT_DTC),
        ):
            if self._stop_event.is_set():
                return
            try:
                value = self._connection.query(command).value
                if not isinstance(value, (list, tuple)):
                    counts[category] = None
                    continue
                category_rows = [
                    DiagnosticCode(str(code), category, str(description))
                    for code, description in value
                ]
            except Exception as error:
                counts[category] = None
                self._event_sink.publish(AppEvent(EventChannel.DEBUG, "Couldn’t read {} codes: {}".format(category.lower(), error)))
                continue
            counts[category] = len(category_rows)
            rows.extend(category_rows)
        if not self._stop_event.is_set():
            self._event_sink.publish(AppEvent(EventChannel.DIAGNOSTIC_CODES, (tuple(rows), counts)))

    def _publish_readiness(self):
        rows = []
        try:
            value = self._connection.query(obd.commands.STATUS).value
            if value is not None:
                for attribute, name in READINESS_MONITORS:
                    monitor = getattr(value, attribute)
                    supported = bool(monitor.available)
                    status = "Unsupported" if not supported else "Ready" if monitor.complete else "Not ready"
                    rows.append(ReadinessMonitor(name, status, supported))
        except Exception as error:
            rows.clear()
            self._event_sink.publish(AppEvent(EventChannel.DEBUG, "Couldn’t read readiness: {}".format(error)))
        if not self._stop_event.is_set():
            self._event_sink.publish(AppEvent(EventChannel.READINESS, (tuple(rows), not rows)))

    def _publish_freeze_frame(self):
        rows = []
        excluded = {b"0200", b"0220", b"0240", b"0260", b"0280", b"02A0", b"02C0"}
        for command in obd.commands[2]:
            if not command or command.command in excluded:
                continue
            response = self._connection.query(command)
            if response.value is not None:
                rows.append(FreezeFrameReading(
                    command.command.decode(errors="ignore").upper(),
                    command.desc,
                    self._format_value(response.value)[2],
                ))
        if self._stop_event.is_set():
            return
        self._event_sink.publish(AppEvent(EventChannel.FREEZE_FRAME, tuple(rows)))

    def _publish_misfire(self):
        rows = []
        for cylinder in range(1, 13):
            command = getattr(
                obd.commands, "MONITOR_MISFIRE_CYLINDER_{}".format(cylinder), None
            )
            if command is None or not self._connection.supports(command):
                continue
            response = self._connection.query(command)
            value = getattr(response, "value", None)
            test = getattr(value, "MISFIRE_COUNT", None)
            # Real monitors return a MonitorTest. Demo supplies a scalar count.
            count = getattr(test, "value", test)
            count = getattr(count, "magnitude", count)
            if count is None or not isfinite(count) or count < 0:
                rows.append(MisfireResult(cylinder, "No data", None))
            else:
                result = "1 misfire" if count == 1 else "{:g} misfires".format(count)
                rows.append(MisfireResult(cylinder, result, count))
        if not self._stop_event.is_set():
            self._event_sink.publish(AppEvent(EventChannel.MISFIRE, tuple(rows)))

    def _voltage(self):
        try:
            return str(self._connection.query(obd.commands.ELM_VOLTAGE).value)
        except Exception:
            return "----"

    def _format_value(self, value):
        value = self._convert_measurement(value)
        magnitude = getattr(value, "magnitude", None)
        unit = str(getattr(value, "unit", ""))
        if magnitude is not None:
            try:
                numeric = float(magnitude)
                return numeric, unit, "{:.2f}".format(numeric).rstrip("0").rstrip(".")
            except (TypeError, ValueError):
                pass
        if isinstance(value, bytes):
            value = value.decode(errors="ignore")
        return 0.0, unit, str(value)

    def _convert_measurement(self, value):
        magnitude = getattr(value, "magnitude", None)
        unit = str(getattr(value, "unit", ""))
        if magnitude is None or not unit:
            return value
        metric = self._config.measurement_system == "METRIC"
        normalized = unit.lower().replace("°", "").replace(" ", "")
        targets = {
            True: {
                "mph": ("kilometer/hour", 1.609344, "km/h"),
                "psi": ("kilopascal", 6.894757, "kPa"),
                "f": ("degree_Celsius", None, "C"),
                "degree_fahrenheit": ("degree_Celsius", None, "C"),
            },
            False: {
                "km/h": ("mile/hour", 0.621371, "mph"),
                "kph": ("mile/hour", 0.621371, "mph"),
                "kilometer/hour": ("mile/hour", 0.621371, "mph"),
                "kpa": ("psi", 0.145038, "psi"),
                "c": ("degree_Fahrenheit", None, "F"),
                "degree_celsius": ("degree_Fahrenheit", None, "F"),
            },
        }
        match = next(
            (entry for key, entry in targets[metric].items() if normalized == key),
            None,
        )
        if match is None:
            return value
        target, factor, label = match
        try:
            return value.to(target)
        except (AttributeError, TypeError, ValueError):
            numeric = float(magnitude)
            if factor is not None:
                numeric *= factor
            elif metric:
                numeric = (numeric - 32.0) * 5.0 / 9.0
            else:
                numeric = numeric * 9.0 / 5.0 + 32.0

            class ConvertedValue:
                pass

            converted = ConvertedValue()
            converted.magnitude = numeric
            converted.unit = label
            return converted

    @staticmethod
    def _progress(name, value):
        maximums = {
            "RPM": 8000.0, "SPEED": 140.0, "COOLANT_TEMP": 120.0,
            "ENGINE_LOAD": 100.0, "THROTTLE_POS": 100.0, "FUEL_LEVEL": 100.0,
            "CONTROL_MODULE_VOLTAGE": 16.0,
        }
        maximum = maximums.get(name, 100.0)
        return max(0.0, min(1.0, value / maximum))
