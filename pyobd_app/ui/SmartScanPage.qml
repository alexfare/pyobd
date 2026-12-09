import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ColumnLayout {
    id: root
    property bool advanced: false
    property string sensorQuery: ""
    spacing: 12

    Rectangle {
        Layout.fillWidth: true
        Layout.margins: 18
        Layout.bottomMargin: 0
        Layout.preferredHeight: scanSetup.implicitHeight + 36
        radius: 14
        color: "white"
        border.color: "#dce3ec"

        GridLayout {
            id: scanSetup
            anchors.fill: parent
            anchors.margins: 18
            columns: 4
            columnSpacing: 14
            rowSpacing: 10

            Label { text: "What did you notice?"; font.bold: true; color: "#172033" }
            ComboBox {
                id: concernBox
                Layout.fillWidth: true
                model: appModel.smartScanIssues
                textRole: "name"
                valueRole: "id"
                enabled: !appModel.smartScanActive
                currentIndex: indexOfValue(appModel.smartScanIssueID)
                onActivated: appModel.select_smart_scan_issue(currentValue)
            }
            Label { text: "Test"; font.bold: true; color: "#172033" }
            ComboBox {
                Layout.preferredWidth: 150
                model: [{name: "While parked", mode: "Idle"}, {name: "While driving", mode: "Drive"}]
                textRole: "name"
                valueRole: "mode"
                enabled: !appModel.smartScanActive
                currentIndex: appModel.smartScanMode === "Idle" ? 0 : 1
                onActivated: appModel.set_smart_scan_mode(currentValue)
            }

            Label { text: "Duration"; font.bold: true; color: "#172033" }
            ComboBox {
                id: durationBox
                Layout.preferredWidth: 180
                model: [
                    { label: "5 minutes", value: 5 },
                    { label: "10 minutes", value: 10 },
                    { label: "15 minutes", value: 15 },
                    { label: "20 minutes", value: 20 },
                    { label: "30 minutes", value: 30 },
                    { label: "Continuous", value: 0 }
                ]
                textRole: "label"
                valueRole: "value"
                enabled: !appModel.smartScanActive
                currentIndex: indexOfValue(appModel.smartScanDuration)
                onActivated: appModel.set_smart_scan_duration(Number(currentValue))
            }
            Label { text: "Vehicle"; font.bold: true; color: "#172033" }
            RowLayout {
                Layout.fillWidth: true
                Label {
                    text: appModel.connected && appModel.connectionTransport === "Demo" ? "Demo vehicle"
                        : appModel.smartScanVehicleName || "Profile optional"
                    color: "#172033"
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }
                Button { text: "Profiles"; enabled: !appModel.smartScanActive; onClicked: appModel.select_page("Vehicles") }
            }

            Label {
                text: appModel.smartScanDescription
                color: "#64748b"
                wrapMode: Text.Wrap
                Layout.columnSpan: 4
                Layout.fillWidth: true
            }

            RowLayout {
                Layout.columnSpan: 4
                Layout.fillWidth: true
                Label {
                    text: appModel.smartScanMode === "Drive" ? "Start while parked. Review the scan after you stop." : "Start with the vehicle safely parked and the engine at idle."
                    color: appModel.smartScanMode === "Drive" ? "#b45309" : "#64748b"
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                }
                Label { text: appModel.smartScanRemainingText; color: "#2878f0"; font.bold: true }
                Button {
                    text: appModel.smartScanActive ? "Stop and save" : appModel.connected ? "Start scan" : "Connect adapter"
                    highlighted: !appModel.smartScanActive
                    onClicked: {
                        if (appModel.smartScanActive) appModel.stop_smart_scan()
                        else if (!appModel.connected) appModel.open_settings("Connection")
                        else if (appModel.smartScanProfileMismatch) profileMismatch.open()
                        else appModel.start_smart_scan()
                    }
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Layout.leftMargin: 18
        Layout.rightMargin: 18
        Label {
            text: appModel.smartScanStatus || (appModel.connected && appModel.smartScanSelectedCount > 0
                ? appModel.smartScanSelectedCount + (appModel.smartScanSelectedCount === 1 ? " sensor ready to record" : " sensors ready to record")
                : "Smart Scan records sensor readings and saves them for review.")
            color: "#64748b"
            Layout.fillWidth: true
            wrapMode: Text.Wrap
        }
        Button { text: "Review scan"; visible: !!appModel.smartScanResult.readings; onClicked: results.open() }
        Button { text: "Past scans"; onClicked: appModel.select_page("Sessions") }
        Button { text: root.advanced ? "Hide advanced options" : "Advanced options"; onClicked: root.advanced = !root.advanced }
    }

    SmartScanResultsDialog { id: results; scan: appModel.smartScanResult }

    Dialog {
        id: profileMismatch
        anchors.centerIn: Overlay.overlay
        width: 520
        title: "Vehicle profile doesn’t match"
        modal: true
        contentItem: Label {
            text: "The connected vehicle’s VIN differs from the VIN in \"" + appModel.smartScanVehicleName
                + "\". Set up a profile for this vehicle, or record now with the sensor ranges left blank."
            wrapMode: Text.Wrap
        }
        footer: DialogButtonBox {
            Button { text: "Cancel"; onClicked: profileMismatch.reject() }
            Button {
                text: "Continue without ranges"
                onClicked: { profileMismatch.close(); appModel.start_smart_scan(true) }
            }
            Button {
                text: "Set up vehicle profile"
                highlighted: true
                onClicked: { profileMismatch.close(); appModel.resolve_smart_scan_profile() }
            }
        }
    }

    RowLayout {
        visible: root.advanced
        Layout.fillWidth: true
        Layout.leftMargin: 18
        Layout.rightMargin: 18
        TextField { placeholderText: "Find a sensor or PID"; onTextChanged: root.sensorQuery = text.trim().toLowerCase() }
        Label {
            text: appModel.smartScanProfileMismatch ? "Select a matching profile to use or edit saved ranges."
                : appModel.smartScanVehicleName ? "Enter optional ranges in " + appModel.smartScanUnits.toLowerCase() + " units. Leave either limit blank if you only need one."
                : "Choose a vehicle profile to save sensor ranges for future scans."
            color: "#64748b"
            wrapMode: Text.Wrap
            Layout.fillWidth: true
        }
        Button { text: "Reset recommendations"; enabled: !appModel.smartScanActive; onClicked: appModel.reset_smart_scan_pids() }
    }

    Rectangle {
        visible: root.advanced
        Layout.fillWidth: true
        Layout.leftMargin: 18
        Layout.rightMargin: 18
        Layout.preferredHeight: 38
        color: "#e7edf5"
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            Item { Layout.preferredWidth: 32 }
            Label { text: "PID"; Layout.preferredWidth: 70; font.bold: true; color: "#64748b" }
            Label { text: "Sensor"; Layout.fillWidth: true; font.bold: true; color: "#64748b" }
            Label { text: "Role"; Layout.preferredWidth: 90; font.bold: true; color: "#64748b" }
            Label { text: "Availability"; Layout.preferredWidth: 110; font.bold: true; color: "#64748b" }
            Label { text: "Vehicle range"; Layout.preferredWidth: 270; font.bold: true; color: "#64748b" }
        }
    }

    ListView {
        id: pidList
        visible: root.advanced
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: 0
        Layout.leftMargin: 18
        Layout.rightMargin: 18
        Layout.bottomMargin: 18
        clip: true
        spacing: 1
        model: root.advanced ? appModel.smartScanPIDRows.filter(row =>
            (row.pid + " " + row.name).toLowerCase().includes(root.sensorQuery)) : []
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AlwaysOn }

        delegate: Rectangle {
            required property int index
            required property var modelData
            width: pidList.width
            height: 72
            color: index % 2 ? "#f8fafc" : "white"
            border.color: "#e7edf5"

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                spacing: 8

                CheckBox {
                    Layout.preferredWidth: 32
                    checked: modelData.selected
                    enabled: !appModel.smartScanActive && (!appModel.connected || modelData.supported)
                    onClicked: appModel.toggle_smart_scan_pid(modelData.pid)
                }
                Label { text: modelData.pid; Layout.preferredWidth: 70; color: "#64748b" }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Label { text: modelData.name; Layout.fillWidth: true; font.bold: true; color: "#172033"; elide: Text.ElideRight }
                    Label { text: modelData.reason; Layout.fillWidth: true; color: "#64748b"; elide: Text.ElideRight }
                }
                Label { text: modelData.role; Layout.preferredWidth: 90; color: modelData.role === "Essential" ? "#1d4ed8" : "#64748b"; font.bold: modelData.role === "Essential" }
                Label { text: modelData.supportText; Layout.preferredWidth: 110; color: modelData.supported ? "#16834b" : "#64748b" }
                RowLayout {
                    Layout.preferredWidth: 270
                    enabled: appModel.smartScanVehicleName.length > 0 && !appModel.smartScanActive && !appModel.smartScanProfileMismatch
                    TextField { id: minimumField; Layout.preferredWidth: 78; placeholderText: "Min"; text: modelData.minimum; enabled: !appModel.smartScanActive }
                    Label { text: "to"; color: "#64748b" }
                    TextField { id: maximumField; Layout.preferredWidth: 78; placeholderText: "Max"; text: modelData.maximum; enabled: !appModel.smartScanActive }
                    Button {
                        text: modelData.rangeConfirmed ? "Save" : "Confirm units"
                        enabled: !appModel.smartScanActive
                        onClicked: appModel.save_smart_scan_range(modelData.pid, minimumField.text, maximumField.text)
                    }
                }
            }
        }
    }
    Item { visible: !root.advanced; Layout.fillHeight: true }
}
