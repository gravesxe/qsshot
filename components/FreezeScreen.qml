/*
 * This file contains code based on "HyprQuickshot"
 * Original Author: JamDon2 (Copyright 2025)
 * Licensed under the MIT License.
 *
 * Modifications and other code: Copyright (c) 2026 Ronin-CK
 *
 * Copyright (c) 2025 JamDon2
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

import QtQuick
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: root

    property var targetScreen: Quickshell.screens[0]
    // false: no still, the live screen shows through the dim overlay
    property bool freeze: true
    // Still files from shell.qml (grabbed before the overlay appeared): the
    // monitor at the key press with the real cursor (stillWith), a later one
    // without it (stillClean), and a small box without the cursor
    // (stillPatch, at patchRect in window coordinates). stillWith shows when
    // showWith, with the patch on top when showPatch (cursor hidden);
    // else stillClean. All stay loaded so switching is instant.
    property string stillWith: ""
    property string stillClean: ""
    property string stillPatch: ""
    property rect patchRect: Qt.rect(0, 0, 0, 0)
    property bool showWith: false
    property bool showPatch: false
    // The still grab failed: freeze with a ScreencopyView instead (Hyprland
    // bakes the cursor into it, so Hide can't remove that one)
    property bool useScreencopy: false
    // Extra condition set by the owner (shell.qml: the compositor's monitor
    // data has loaded, which the capture geometry needs)
    property bool extraReady: true
    // Ready once there is something to show: the still's first frame, or as
    // soon as extraReady when not freezing
    property bool isReady: extraReady && (!freeze || (useScreencopy ? screencopy.hasContent : stillWithImage.status === Image.Ready && (root.showWith || stillCleanImage.status === Image.Ready) && (!stillPatch || stillPatchImage.status === Image.Ready)))
    property alias contentItem: root.contentItem
    // What shows as the frozen screen (the editor's blur boxes blur it), or
    // null when not freezing
    readonly property Item backdrop: !freeze ? null : useScreencopy ? screencopy : showWith ? stillWithImage : stillCleanImage

    screen: targetScreen
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
    color: "transparent"

    anchors {
        left: true
        right: true
        top: true
        bottom: true
    }

    ScreencopyView {
        id: screencopy
        // Not even created when not freezing: no copy of the screen is made
        captureSource: root.freeze && root.useScreencopy ? root.targetScreen : null
        visible: root.freeze && root.useScreencopy
        anchors.fill: parent
        z: -1
    }

    Image {
        id: stillWithImage

        source: root.freeze && root.stillWith ? "file://" + root.stillWith : ""
        visible: root.freeze && !root.useScreencopy && root.showWith
        asynchronous: true
        cache: false
        anchors.fill: parent
        z: -1
    }

    Image {
        id: stillCleanImage

        // Loaded only when shown (most of the time the patch covers the
        // cursor on stillWith): one big image less to decode before the
        // overlay can appear
        source: root.freeze && root.stillClean && !root.showWith ? "file://" + root.stillClean : ""
        visible: root.freeze && !root.useScreencopy && !root.showWith
        asynchronous: true
        cache: false
        anchors.fill: parent
        z: -1
    }

    Image {
        id: stillPatchImage

        source: root.freeze && root.stillPatch ? "file://" + root.stillPatch : ""
        visible: root.freeze && !root.useScreencopy && root.showPatch && !!root.stillPatch
        asynchronous: true
        cache: false
        x: root.patchRect.x
        y: root.patchRect.y
        width: root.patchRect.width
        height: root.patchRect.height
        z: -1
    }

}
