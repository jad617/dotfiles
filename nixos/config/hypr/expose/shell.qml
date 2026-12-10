// Exposé (CTRL + up): every window of each screen, side by side, live, like
// macOS Exposé / Mission Control's window spread. Windows hidden behind a
// fullscreen one (a game) or on another workspace show up too: each preview
// is captured on its own.
//
// Windows are grouped in one panel per workspace (slot order, empty ones left
// out); the workspace the screen is on has the blue border and "current".
// Click a window (or Enter on the selected one) to go there, click a panel's
// header to go to that workspace; Escape, a click on the background or
// CTRL + up again closes. Left / Right / Tab move the selection, Up / Down
// jump to the previous / next workspace. Going there runs expose_pick() /
// expose_workspace() in hyprland.lua, so the other screens follow like the
// slot keys (paired / locked).
//
// Runs as its own small Quickshell instance next to Caelestia's, started by
// expose.sh (the CTRL + up bind) and at login.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    property bool open: false

    // Catppuccin Macchiato
    readonly property color dim: "#d91e2030"     // crust, mostly opaque
    readonly property color panel: "#24273a"     // base
    readonly property color tile: "#363a4f"      // surface0
    readonly property color line: "#494d64"      // surface1
    readonly property color accent: "#8aadf4"    // blue
    readonly property color text: "#cad3f5"
    readonly property color subtext: "#a5adcb"
    readonly property color crust: "#181926"

    function show(): void {
        Hyprland.refreshToplevels();
        Hyprland.refreshWorkspaces();
        Hyprland.refreshMonitors();
        root.open = true;
    }

    // Evaluated as Lua by Hyprland 0.57 (see expose_pick / expose_workspace in hyprland.lua)
    function pick(address: string): void {
        root.open = false;
        const addr = address.startsWith("0x") ? address : "0x" + address;
        Hyprland.dispatch(`expose_pick('${addr}')`);
    }
    function goWorkspace(id: int): void {
        root.open = false;
        Hyprland.dispatch(`expose_workspace(${id})`);
    }

    function slot(id: int): int { return ((id - 1) % 10) + 1; }

    // Grid for windows of these sizes in a W × H box that makes them biggest:
    // try every column count, keep the one whose smallest scale is largest
    function bestGrid(sizes, W, H, gap, label) {
        const n = sizes.length;
        let best = null;
        for (let cols = 1; cols <= n; cols++) {
            const rows = Math.ceil(n / cols);
            const cw = (W - (cols - 1) * gap) / cols;
            const ch = (H - (rows - 1) * gap) / rows - label;
            if (cw <= 0 || ch <= 0) continue;
            let s = Infinity;
            for (const sz of sizes) s = Math.min(s, cw / sz[0], ch / sz[1]);
            if (!best || s > best.s) best = { cols, rows, cw, ch, s };
        }
        return best;
    }

    IpcHandler {
        target: "expose"

        function toggle(): void {
            if (root.open) root.open = false;
            else root.show();
        }
        function open(): void { root.show(); }
        function close(): void { root.open = false; }
    }

    // Windows made fresh on every open: hidden-then-shown layer surfaces came
    // back blank
    LazyLoader {
        active: root.open

        Variants {
            model: Quickshell.screens

            PanelWindow {
                id: win

                required property ShellScreen modelData
                screen: modelData

                readonly property var hmon: Hyprland.monitors.values.find(m => m.name === modelData.name) ?? null
                readonly property int currentWs: hmon?.activeWorkspace?.id ?? -1
                readonly property bool focusedScreen: Hyprland.focusedMonitor?.name === modelData.name

                color: "transparent"
                anchors { top: true; bottom: true; left: true; right: true }
                WlrLayershell.layer: WlrLayer.Overlay
                WlrLayershell.namespace: "expose"
                WlrLayershell.exclusionMode: ExclusionMode.Ignore
                // Keys go to the focused screen's layer only
                WlrLayershell.keyboardFocus: focusedScreen ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

                // This screen's windows (not the scratchpad), grouped by workspace
                // in slot order, left → right inside each
                readonly property var groups: {
                    const by = {};
                    for (const t of Hyprland.toplevels.values) {
                        if (t.monitor?.name !== modelData.name || !t.workspace || t.workspace.id <= 0 || !t.wayland) continue;
                        if (!by[t.workspace.id]) by[t.workspace.id] = [];
                        by[t.workspace.id].push(t);
                    }
                    return Object.keys(by).map(Number).sort((a, b) => a - b).map(id => ({
                        id,
                        windows: by[id].sort((a, b) => {
                            const pa = a.lastIpcObject?.at ?? [0, 0], pb = b.lastIpcObject?.at ?? [0, 0];
                            return pa[0] - pb[0] || pa[1] - pb[1];
                        })
                    }));
                }

                readonly property int margin: 48     // around everything
                readonly property int pgap: 28       // between panels
                readonly property int pad: 18        // inside a panel
                readonly property int head: 46       // panel header
                readonly property int gap: 20        // between windows
                readonly property int label: 24      // title under a window

                // Panels (one per workspace) and every window's place on screen.
                // Panels go in rows; each row's width is shared by how wide its
                // windows are side by side. Every row count is tried, the one
                // with the biggest windows wins.
                readonly property var layout: {
                    const G = groups.length;
                    const W = width - 2 * margin, H = height - 2 * margin;
                    if (G === 0 || W <= 0 || H <= 0) return { panels: [], tiles: [] };
                    const sizeOf = t => {
                        const s = t.lastIpcObject?.size;
                        return s && s[0] > 0 && s[1] > 0 ? s : [1600, 900];
                    };
                    let best = null;
                    for (let per = 1; per <= G; per++) {
                        const rows = Math.ceil(G / per);
                        if (best && rows === best.rows) continue;
                        const rowH = (H - (rows - 1) * pgap) / rows;
                        let score = Infinity;
                        const plan = [];
                        for (let r = 0; r < rows; r++) {
                            const gs = groups.slice(r * per, r * per + per);
                            const weights = gs.map(g => Math.max(1, g.windows.reduce((a, t) => a + sizeOf(t)[0] / sizeOf(t)[1], 0)));
                            const sum = weights.reduce((a, b) => a + b, 0);
                            const free = W - (gs.length - 1) * pgap;
                            gs.forEach((g, i) => {
                                const pw = free * weights[i] / sum;
                                const grid = root.bestGrid(g.windows.map(sizeOf), pw - 2 * pad, rowH - head - 2 * pad, gap, label);
                                score = Math.min(score, grid ? grid.s : 0);
                                plan.push({ g, r, i, pw, grid });
                            });
                        }
                        if (!best || score > best.score) best = { rows, rowH, per, score, plan };
                    }

                    // Shrink each panel around its windows (all at the same scale
                    // so sizes compare), then center rows and panels
                    const s = Math.min(best.score, 1);
                    const panels = [], tiles = [];
                    const byRow = [];
                    for (const p of best.plan) {
                        const grid = p.grid;
                        const sizes = p.g.windows.map(sizeOf);
                        // columns' content width = widest window in that column
                        const colW = Array(grid.cols).fill(0), rowHs = Array(grid.rows).fill(0);
                        sizes.forEach((sz, k) => {
                            const c = k % grid.cols, rr = Math.floor(k / grid.cols);
                            colW[c] = Math.max(colW[c], sz[0] * s);
                            rowHs[rr] = Math.max(rowHs[rr], sz[1] * s + label);
                        });
                        const innerW = colW.reduce((a, b) => a + b, 0) + (grid.cols - 1) * gap;
                        const innerH = rowHs.reduce((a, b) => a + b, 0) + (grid.rows - 1) * gap;
                        const pw = Math.max(innerW + 2 * pad, 220);
                        const ph = innerH + head + 2 * pad;
                        if (!byRow[p.r]) byRow[p.r] = [];
                        byRow[p.r].push({ p, sizes, colW, rowHs, innerW, pw, ph });
                    }
                    const rowsH = byRow.map(row => Math.max(...row.map(x => x.ph)));
                    let y = margin + (H - rowsH.reduce((a, b) => a + b, 0) - (byRow.length - 1) * pgap) / 2;
                    byRow.forEach((row, r) => {
                        const rowW = row.reduce((a, x) => a + x.pw, 0) + (row.length - 1) * pgap;
                        let x = margin + (W - rowW) / 2;
                        for (const it of row) {
                            const py = y + (rowsH[r] - it.ph) / 2;
                            const id = it.p.g.id;
                            panels.push({ id, x, y: py, w: it.pw, h: it.ph, count: it.p.g.windows.length });
                            // windows: rows of the grid, each row centered in the panel
                            let ty = py + head + pad;
                            const cols = it.p.grid.cols;
                            for (let rr = 0; rr * cols < it.sizes.length; rr++) {
                                const idx = [...Array(Math.min(cols, it.sizes.length - rr * cols)).keys()].map(c => rr * cols + c);
                                const lineW = idx.reduce((a, k) => a + it.sizes[k][0] * s, 0) + (idx.length - 1) * gap;
                                let tx = x + (it.pw - lineW) / 2;
                                for (const k of idx) {
                                    const w = it.sizes[k][0] * s, h = it.sizes[k][1] * s;
                                    tiles.push({ t: it.p.g.windows[k], ws: id, x: tx, y: ty + (it.rowHs[rr] - label - h) / 2, w, h });
                                    tx += w + gap;
                                }
                                ty += it.rowHs[rr] + gap;
                            }
                            x += it.pw + pgap;
                        }
                        y += rowsH[r] + pgap;
                    });
                    return { panels, tiles };
                }

                property int selected: 0
                // Start on the focused window when it's on this screen
                Component.onCompleted: selected = Math.max(0, layout.tiles.findIndex(x => x.t.activated))

                Rectangle {
                    anchors.fill: parent
                    color: root.dim
                    opacity: 0
                    Component.onCompleted: opacity = 1
                    Behavior on opacity { NumberAnimation { duration: 140 } }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.open = false
                    }
                }

                Text {
                    anchors.centerIn: parent
                    visible: win.layout.tiles.length === 0
                    text: "No windows on this screen"
                    color: root.subtext
                    font.pixelSize: 20
                }

                Item {
                    anchors.fill: parent
                    focus: true

                    Keys.onPressed: event => {
                        const tiles = win.layout.tiles, n = tiles.length;
                        if (event.key === Qt.Key_Escape) root.open = false;
                        else if (n === 0) return;
                        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                            root.pick(tiles[win.selected].t.address);
                        else if (event.key === Qt.Key_Right || (event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier)))
                            win.selected = (win.selected + 1) % n;
                        else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backtab)
                            win.selected = (win.selected - 1 + n) % n;
                        else if (event.key === Qt.Key_Down || event.key === Qt.Key_Up) {
                            // first window of the next / previous workspace
                            const ids = win.layout.panels.map(p => p.id);
                            const at = ids.indexOf(tiles[win.selected].ws);
                            const to = ids[(at + (event.key === Qt.Key_Down ? 1 : -1) + ids.length) % ids.length];
                            win.selected = tiles.findIndex(x => x.ws === to);
                        } else return;
                        event.accepted = true;
                    }
                }

                // Workspace panels
                Repeater {
                    model: win.layout.panels

                    Rectangle {
                        id: pnl

                        required property var modelData
                        readonly property bool current: modelData.id === win.currentWs
                        readonly property bool holdsSel: win.layout.tiles[win.selected]?.ws === modelData.id

                        x: modelData.x; y: modelData.y
                        width: modelData.w; height: modelData.h
                        radius: 16
                        color: root.panel
                        opacity: current || holdsSel ? 1 : 0.82
                        border.width: current ? 3 : 1
                        border.color: current ? root.accent : root.line

                        // Header: slot number, "current", window count. Click = go to that workspace
                        Item {
                            id: header
                            x: win.pad; y: 0
                            width: parent.width - 2 * win.pad
                            height: win.head

                            Rectangle {
                                id: badge
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.verticalCenterOffset: 4
                                width: 34; height: 34; radius: 10
                                color: pnl.current ? root.accent : root.tile
                                Text {
                                    anchors.centerIn: parent
                                    text: root.slot(pnl.modelData.id)
                                    color: pnl.current ? root.crust : root.text
                                    font.pixelSize: 19
                                    font.bold: true
                                }
                            }
                            Text {
                                anchors.left: badge.right
                                anchors.leftMargin: 12
                                anchors.verticalCenter: badge.verticalCenter
                                text: `Workspace ${root.slot(pnl.modelData.id)}`
                                color: pnl.current ? root.text : root.subtext
                                font.pixelSize: 16
                                font.bold: pnl.current
                            }
                            Text {
                                anchors.right: parent.right
                                anchors.verticalCenter: badge.verticalCenter
                                text: pnl.current ? "current" : (headMouse.containsMouse ? "go there" : `${pnl.modelData.count} window${pnl.modelData.count > 1 ? "s" : ""}`)
                                color: pnl.current ? root.accent : (headMouse.containsMouse ? root.text : root.subtext)
                                font.pixelSize: 13
                                font.bold: pnl.current
                            }
                            MouseArea {
                                id: headMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.goWorkspace(pnl.modelData.id)
                            }
                        }
                    }
                }

                // Windows
                Repeater {
                    model: win.layout.tiles

                    Item {
                        id: cell

                        required property var modelData
                        required property int index
                        readonly property var t: modelData.t
                        readonly property bool sel: win.selected === index

                        x: modelData.x; y: modelData.y
                        width: modelData.w; height: modelData.h

                        Rectangle {
                            id: frame
                            anchors.fill: parent
                            anchors.margins: -3
                            radius: 10
                            color: root.tile
                            border.width: 3
                            border.color: cell.sel ? root.accent : "transparent"
                            scale: cell.sel ? 1.02 : 1
                            Behavior on scale { NumberAnimation { duration: 100 } }

                            ScreencopyView {
                                anchors.fill: parent
                                anchors.margins: 3
                                captureSource: cell.t.wayland
                                live: true
                            }

                            MouseArea {
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: win.selected = cell.index
                                onClicked: root.pick(cell.t.address)
                            }
                        }

                        Text {
                            anchors.top: frame.bottom
                            anchors.topMargin: 5
                            anchors.horizontalCenter: frame.horizontalCenter
                            width: Math.min(implicitWidth, cell.width + 20)
                            elide: Text.ElideRight
                            text: cell.t.title || (cell.t.lastIpcObject?.class ?? "")
                            color: cell.sel ? root.text : root.subtext
                            font.pixelSize: 14
                            font.bold: cell.sel
                        }
                    }
                }
            }
        }
    }
}
