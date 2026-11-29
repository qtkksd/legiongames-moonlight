import QtQuick 2.0
import QtQuick.Controls 2.2

import SystemProperties 1.0

NavigableMessageDialog {
    // Errors use the notice danger tone, so the panel outline and heading are
    // the same color as a danger notice.
    tone: "danger"
    standardButtons: Dialog.Ok | (SystemProperties.hasBrowser ? Dialog.Help : 0)
}
