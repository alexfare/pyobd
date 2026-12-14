package com.farebros.pyobd

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.text.NumberFormat
import java.util.concurrent.Executors
import kotlin.math.sin

class MainActivity : Activity() {
    private enum class Connection { OFFLINE, DEMO, CONNECTING, WIFI }

    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val valueFormat = NumberFormat.getNumberInstance().apply { maximumFractionDigits = 1 }
    private val readings = mutableMapOf<Sensor, Double?>()
    private val valueLabels = mutableMapOf<Sensor, TextView>()
    private var supported = emptySet<Sensor>()
    private var connection = Connection.OFFLINE
    private var socket: Socket? = null
    private var liveData = false
    private var demoTick = 0
    private var status = "Connect an adapter or explore with Demo mode."
    @Volatile private var foreground = false

    private lateinit var body: LinearLayout
    private lateinit var connectionStatus: TextView
    private lateinit var demoButton: Button
    private lateinit var wifiButton: Button
    private lateinit var disconnectButton: Button
    private lateinit var overviewButton: Button
    private lateinit var liveButton: Button

    private val demoRunner = object : Runnable {
        override fun run() {
            if (!foreground || connection != Connection.DEMO) return
            val wave = sin(demoTick++ / 10.0)
            readings[Sensor.RPM] = 840 + 90 * wave
            readings[Sensor.SPEED] = 0.0
            readings[Sensor.COOLANT] = 89 + 2 * wave
            readings[Sensor.LOAD] = 22 + 5 * wave
            readings[Sensor.THROTTLE] = 12 + 2 * wave
            updateReadings()
            handler.postDelayed(this, 400)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        liveData = savedInstanceState?.getBoolean("liveData") ?: false
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.rgb(16, 22, 37))
            setOnApplyWindowInsetsListener { view, insets ->
                if (Build.VERSION.SDK_INT >= 30) {
                    val safe = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                    view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
                } else {
                    @Suppress("DEPRECATION")
                    view.setPadding(
                        insets.systemWindowInsetLeft, insets.systemWindowInsetTop,
                        insets.systemWindowInsetRight, insets.systemWindowInsetBottom,
                    )
                }
                insets
            }
        }
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(16), dp(20), dp(6))
            addView(label("pyOBD Mobile", 30, bold = true))
        }
        connectionStatus = label("", 14, muted = true)
        header.addView(connectionStatus)

        demoButton = action("Try Demo") { startDemo() }
        wifiButton = action("Connect Wi-Fi") { showWifiSettings() }
        disconnectButton = action("Disconnect") { resetConnection() }
        header.addView(buttonRow(demoButton, wifiButton, disconnectButton))
        layout.addView(header)

        body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(10), dp(20), dp(20))
        }
        val scroll = ScrollView(this).apply { addView(body) }
        layout.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))

        overviewButton = action("Overview") { selectLiveData(false) }
        liveButton = action("Live Data") { selectLiveData(true) }
        layout.addView(buttonRow(overviewButton, liveButton).apply {
            setPadding(dp(16), 0, dp(16), dp(6))
        })
        setContentView(layout)
        updateConnection()
        renderPage()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("liveData", liveData)
        super.onSaveInstanceState(outState)
    }

    override fun onStart() {
        super.onStart()
        foreground = true
        if (connection == Connection.DEMO) handler.post(demoRunner)
    }

    override fun onStop() {
        foreground = false
        handler.removeCallbacks(demoRunner)
        super.onStop()
    }

    override fun onDestroy() {
        closeSocket()
        worker.shutdownNow()
        handler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    private fun showWifiSettings() {
        val preferences = getSharedPreferences("adapter", MODE_PRIVATE)
        val fields = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(8), dp(24), 0)
            addView(label("Join your adapter’s Wi-Fi network in Android Settings first.", 14))
        }
        val host = EditText(this).apply {
            hint = "Adapter host"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            setText(preferences.getString("host", "192.168.0.10"))
            setSingleLine(true)
        }
        val port = EditText(this).apply {
            hint = "Port"
            inputType = InputType.TYPE_CLASS_NUMBER
            setText(preferences.getInt("port", 35000).toString())
        }
        fields.addView(host)
        fields.addView(port)
        val dialog = AlertDialog.Builder(this).setTitle("Wi-Fi adapter")
            .setView(fields).setNegativeButton("Cancel", null)
            .setPositiveButton("Connect", null).show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val address = host.text.toString().trim()
            val portNumber = port.text.toString().toIntOrNull()
            when {
                address.isEmpty() -> host.error = "Enter the adapter host."
                portNumber == null || portNumber !in 1..65535 -> port.error = "Enter a port from 1 to 65535."
                else -> {
                    preferences.edit().putString("host", address).putInt("port", portNumber).apply()
                    dialog.dismiss()
                    connectWifi(address, portNumber)
                }
            }
        }
    }

    private fun connectWifi(host: String, port: Int) {
        resetConnection()
        connection = Connection.CONNECTING
        status = "Connecting to the Wi-Fi adapter…"
        updateConnection()
        val pending = Socket()
        socket = pending
        worker.execute {
            try {
                val connectivity = getSystemService(ConnectivityManager::class.java)
                    ?: throw IOException("Android’s network service is unavailable.")
                @Suppress("DEPRECATION")
                val wifi = connectivity.allNetworks.firstOrNull { network ->
                    connectivity.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
                } ?: throw IOException("Join your adapter’s Wi-Fi network first.")
                wifi.bindSocket(pending)
                pending.connect(InetSocketAddress(wifi.getByName(host), port), 5000)
                Elm327(pending).use { adapter ->
                    val sensors = adapter.discoverSensors()
                    postFor(pending) {
                        supported = sensors
                        connection = Connection.WIFI
                        status = if (sensors.isEmpty()) "Connected. No preview sensors are supported."
                            else "Connected to vehicle · Wi-Fi"
                        updateConnection()
                        updateReadings()
                    }
                    while (!pending.isClosed) {
                        if (foreground && sensors.isNotEmpty()) {
                            for (sensor in sensors) {
                                if (pending.isClosed || !foreground) break
                                val value = adapter.read(sensor)
                                postFor(pending) {
                                    readings[sensor] = value
                                    updateReading(sensor)
                                }
                            }
                        }
                        Thread.sleep(300)
                    }
                }
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            } catch (error: IOException) {
                postFor(pending) {
                    resetConnection(if (error is SocketTimeoutException) "The adapter didn’t respond. Check the connection and ignition."
                        else error.message ?: "The adapter connection failed.")
                }
            } catch (_: SecurityException) {
                postFor(pending) { resetConnection("Android blocked access to the Wi-Fi network.") }
            } finally {
                runCatching { pending.close() }
            }
        }
    }

    private fun postFor(pending: Socket, update: () -> Unit) {
        handler.post { if (socket === pending && !isDestroyed) update() }
    }

    private fun startDemo() {
        resetConnection()
        connection = Connection.DEMO
        status = "Demo · Simulated readings"
        supported = Sensor.entries.toSet()
        demoTick = 0
        updateConnection()
        handler.post(demoRunner)
    }

    private fun closeSocket() {
        val previous = socket
        socket = null
        runCatching { previous?.close() }
    }

    private fun resetConnection(message: String = "Connect an adapter or explore with Demo mode.") {
        closeSocket()
        handler.removeCallbacks(demoRunner)
        connection = Connection.OFFLINE
        supported = emptySet()
        readings.clear()
        status = message
        updateConnection()
        updateReadings()
    }

    private fun updateConnection() {
        connectionStatus.text = status
        demoButton.visibility = if (connection == Connection.OFFLINE) View.VISIBLE else View.GONE
        wifiButton.visibility = demoButton.visibility
        disconnectButton.visibility = if (connection == Connection.OFFLINE) View.GONE else View.VISIBLE
        disconnectButton.text = if (connection == Connection.CONNECTING) "Cancel" else "Disconnect"
    }

    private fun selectLiveData(selected: Boolean) {
        if (liveData == selected) return
        liveData = selected
        renderPage()
    }

    private fun renderPage() {
        body.removeAllViews()
        valueLabels.clear()
        overviewButton.isEnabled = liveData
        liveButton.isEnabled = !liveData
        body.addView(label(if (liveData) "Live Data" else "Vehicle Overview", 23, bold = true))
        val sensors = if (liveData) Sensor.entries else listOf(Sensor.RPM, Sensor.SPEED, Sensor.COOLANT)
        for (sensor in sensors) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(16), dp(14), dp(16), dp(14))
                background = GradientDrawable().apply {
                    setColor(Color.rgb(29, 39, 58))
                    cornerRadius = dp(14).toFloat()
                }
            }
            val heading = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                addView(label(sensor.title, 16, bold = true))
                if (liveData) addView(label("01" + sensor.code, 12, muted = true))
            }
            row.addView(heading, LinearLayout.LayoutParams(0, -2, 1f))
            val value = label("", 16, bold = true).apply { gravity = Gravity.END }
            row.addView(value)
            valueLabels[sensor] = value
            body.addView(row, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(10) })
        }
        updateReadings()
    }

    private fun updateReadings() = valueLabels.keys.forEach(::updateReading)

    private fun updateReading(sensor: Sensor) {
        val value = readings[sensor]
        valueLabels[sensor]?.text = when {
            value != null -> valueFormat.format(value) + " " + sensor.unit
            connection == Connection.WIFI && sensor !in supported -> "Unavailable"
            readings.containsKey(sensor) -> "No data"
            else -> "—"
        }
    }

    private fun label(text: String, size: Int, bold: Boolean = false, muted: Boolean = false) =
        TextView(this).apply {
            this.text = text
            textSize = size.toFloat()
            setTextColor(if (muted) Color.rgb(177, 189, 211) else Color.rgb(246, 249, 255))
            if (bold) setTypeface(typeface, Typeface.BOLD)
        }

    private fun action(title: String, click: () -> Unit) = Button(this).apply {
        text = title
        isAllCaps = false
        setOnClickListener { click() }
    }

    private fun buttonRow(vararg buttons: Button) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        for (button in buttons) addView(button, LinearLayout.LayoutParams(0, -2, 1f))
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density + 0.5f).toInt()
}
