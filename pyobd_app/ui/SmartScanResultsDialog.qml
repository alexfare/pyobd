import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Dialog {
    id: root
    property var scan: ({})
    readonly property var readings: Object.values(scan.readings || {})
    readonly property int flaggedCount: readings.filter(row => row.outside > 0).length
    readonly property bool hasSamples: readings.some(row => row.samples > 0)
    readonly property bool hasComparisons: readings.some(row => row.numeric_samples > 0 && hasRange(row))
    anchors.centerIn: Overlay.overlay
    width: Math.min(720, Overlay.overlay.width - 48)
    height: Math.min(590, Overlay.overlay.height - 48)
    title: "Scan results"
    modal: true
    standardButtons: Dialog.Close

    function hasRange(row) {
        return row.minimum != null || row.maximum != null
    }

    function rangeText(low, high, unit) {
        const suffix = unit ? " " + unit : ""
        if (low == null) return "≤ " + high + suffix
        if (high == null) return "≥ " + low + suffix
        return low === high ? low + suffix : low + " to " + high + suffix
    }

    contentItem: ColumnLayout {
        spacing: 10
        Label { text: root.scan.symptom || "Smart Scan"; font.pixelSize: 20; font.bold: true; Layout.fillWidth: true; wrapMode: Text.Wrap }
        Label {
            text: (root.scan.demo ? "Demo · " : "") + (root.scan.mode === "Drive" ? "While driving" : "While parked")
                + (root.scan.interrupted ? " · Partial recording" : "")
            color: "#64748b"
        }
        Label {
            text: !root.hasSamples ? "No sensor readings were recorded."
                : root.flaggedCount > 0 ? root.flaggedCount + (root.flaggedCount === 1 ? " sensor went" : " sensors went") + " outside saved ranges."
                : root.hasComparisons ? "Compared readings stayed within their saved ranges."
                : root.scan.profile_mismatch ? "No ranges were applied because the selected profile didn’t match the vehicle."
                : "Readings are available below. No saved ranges were applied."
            Layout.fillWidth: true
            wrapMode: Text.Wrap
        }
        ListView {
            id: readingsList
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            model: root.readings
            spacing: 6
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
            delegate: Frame {
                required property var modelData
                width: readingsList.width - 12
                ColumnLayout {
                    width: parent.width
                    RowLayout {
                        Layout.fillWidth: true
                        Label { text: modelData.name; font.bold: true; Layout.fillWidth: true; elide: Text.ElideRight }
                        Label { text: modelData.pid; color: "#64748b" }
                    }
                    Label {
                        text: modelData.numeric_samples > 0 ? "Recorded: " + root.rangeText(modelData.low, modelData.high, modelData.unit)
                            : modelData.samples > 0 ? "Recorded a non-numeric reading" : "No readings captured"
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                    }
                    Label {
                        visible: modelData.numeric_samples > 0
                        text: root.hasRange(modelData) ? "Saved range: " + root.rangeText(modelData.minimum, modelData.maximum, modelData.unit)
                            + " · " + modelData.outside + " of " + modelData.numeric_samples + " readings outside"
                            : "No saved range · " + modelData.numeric_samples + " readings"
                        color: modelData.outside > 0 ? "#b45309" : "#64748b"
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                    }
                }
            }
        }
        Label {
            text: "Use these readings as a starting point for diagnosis."
            color: "#64748b"
            Layout.fillWidth: true
            wrapMode: Text.Wrap
        }
    }
}
