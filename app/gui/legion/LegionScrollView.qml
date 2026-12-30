import QtQuick 2.9
import QtQuick.Controls 2.2

import "Theme.js" as Theme

// Product page scroller. A plain Flickable is used instead of ScrollView so
// the Controls style cannot create its own hidden default ScrollBar objects.
// Only LegionScrollBar exists here, positioned against the right gutter.
Flickable {
    id: control

    property real leftPadding: 0
    property real rightPadding: Theme.scrollbarGutter
    property real topPadding: 0
    property real bottomPadding: 0

    readonly property real availableWidth: Math.max(0, width - leftPadding - rightPadding)
    readonly property real availableHeight: Math.max(0, height - topPadding - bottomPadding)

    contentWidth: availableWidth
    contentHeight: contentItem.childrenRect.height
    clip: true
    flickableDirection: Flickable.VerticalFlick
    boundsBehavior: Flickable.StopAtBounds

    ScrollBar.vertical: LegionScrollBar {
        parent: control
        x: control.width - width
        y: 0
        height: control.height
    }

    // Register the main page scroll with the owning LegionView. The inner
    // diagnostics scroller has a non-page parent and is intentionally skipped.
    Component.onCompleted: {
        if (parent && parent.pageScroll !== undefined && parent.pageScroll === null) {
            parent.pageScroll = control
        }
    }
}
