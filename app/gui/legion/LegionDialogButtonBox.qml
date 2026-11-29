import QtQuick 2.9
import QtQuick.Controls 2.5

import "Theme.js" as Theme

// Shared footer for the product dialogs. Keeps the native DialogButtonBox
// behavior (standard buttons, keyboard/gamepad navigation, help) but renders
// the controls with the same LegionButton style as the rest of the app.
DialogButtonBox {
    id: box

    spacing: Theme.spaceS

    delegate: LegionButton {
        compact: true
        // DialogButtonBox assigns the button text itself. The delegate does
        // not expose the standard-button role, so use one consistent product
        // style for every footer action.
        kind: "secondary"

        Keys.onReturnPressed: clicked()
        Keys.onEnterPressed: clicked()
        Keys.onRightPressed: nextItemInFocusChain(true).forceActiveFocus(Qt.TabFocus)
        Keys.onLeftPressed: nextItemInFocusChain(false).forceActiveFocus(Qt.TabFocus)
    }
}
