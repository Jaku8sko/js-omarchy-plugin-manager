import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Plugin Manager: a plug in the bar that opens a keyboard-driven panel for
// turning shell plugins on and off, and adding, updating and removing your
// own. Everything runs through the stock `omarchy plugin` commands, with
// arguments passed as argv (never through a shell). Adding and updating open
// a terminal, so you see the URL prompt and review the git diff first.
BarWidget {
  id: root
  moduleName: "io.github.6-nine.plugin-manager"

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string selfId: "io.github.6-nine.plugin-manager"
  readonly property string catalogScript: decodeURIComponent(String(Qt.resolvedUrl("catalog.sh")).replace(/^file:\/\//, ""))
  readonly property string terminalLauncher: "omarchy-launch-floating-terminal-with-presentation"

  readonly property color foreground: Commons.Color.popups.text
  readonly property color dim: Commons.Util.alpha(foreground, 0.6)
  readonly property color faint: Commons.Util.alpha(foreground, 0.35)
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: Commons.Color.urgent
  readonly property string fontFamily: Style.font.family
  readonly property int rowHeight: Style.space(50)
  readonly property int maxRows: 7

  signal requestFocus()

  property bool opened: false
  property bool loaded: false
  property var plugins: []
  property string tab: "yours"
  property string query: ""
  property int cursor: 0
  property string confirmId: ""
  property var busyIds: ({})
  property string errorText: ""
  property bool reloadQueued: false
  property var actionQueue: []

  // Groups: named sets of plugin IDs, kept in their own config file so
  // shell.json stays owned by the shell.
  property var groups: []
  property bool groupsLoaded: false
  property bool groupsPendingSave: false
  property string groupsRaw: ""
  property string groupView: "list"
  property string activeGroupId: ""
  property bool creatingGroup: false
  property string newGroupName: ""
  property bool enterHandled: false

  readonly property string groupsPath: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/omarchy/plugin-groups.json"
  readonly property var tabValues: ["yours", "builtin", "groups"]

  readonly property var yours: sortByName(plugins.filter(function(p) { return !p.firstParty }))
  readonly property var builtin: sortByName(plugins.filter(function(p) { return p.firstParty && p.canDisable }))
  readonly property var eligiblePlugins: sortByName(yours.filter(function(p) { return p && p.canDisable && p.id !== root.selfId }))
  readonly property var activeGroup: findGroup(activeGroupId)
  readonly property var activeGroupState: groupState(activeGroup)
  readonly property var groupRows: filterGroups(groups, query)
  readonly property var memberRows: filterRows(activeGroup ? sortByName(plugins.filter(function(p) { return activeGroup.pluginIds.indexOf(p.id) >= 0 })) : [], query)
  readonly property var addRows: filterRows(eligiblePlugins, query)
  readonly property var pluginRows: {
    if (root.tab === "groups") {
      if (root.groupView === "members") return root.memberRows
      if (root.groupView === "add") return root.addRows
      return []
    }
    return filterRows(root.tab === "yours" ? root.yours : root.builtin, root.query)
  }
  readonly property var rows: {
    if (root.tab === "groups" && root.groupView === "list") return root.groupRows
    return root.pluginRows
  }
  readonly property int enabledCount: plugins.filter(function(p) { return p.enabled && p.canDisable }).length
  readonly property bool anyGit: yours.some(function(p) { return p.git })

  onRowsChanged: cursor = Math.max(0, Math.min(cursor, Math.max(0, rows.length - 1)))
  onTabChanged: {
    cursor = 0
    confirmId = ""
    query = ""
    creatingGroup = false
    newGroupName = ""
    groupView = "list"
    activeGroupId = ""
    enterHandled = false
    if (root.opened) Qt.callLater(function() { if (root.opened) root.requestFocus() })
  }
  onQueryChanged: { cursor = 0; confirmId = "" }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- panel lifecycle -----------------------------------------------------

  function open() {
    root.confirmId = ""
    root.errorText = ""
    root.opened = true
    if (!root.groupsLoaded) groupsFile.reload()
    root.reload()
  }

  function close() {
    root.opened = false
    root.confirmId = ""
    root.query = ""
    root.creatingGroup = false
    root.newGroupName = ""
    root.enterHandled = false
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  // ---- data ----------------------------------------------------------------

  function sortByName(list) {
    return list.slice().sort(function(a, b) {
      return String(a.name).toLowerCase().localeCompare(String(b.name).toLowerCase())
    })
  }

  function filterRows(list, q) {
    var needle = String(q || "").trim().toLowerCase()
    if (needle === "") return list
    return list.filter(function(p) {
      return String(p.name).toLowerCase().indexOf(needle) >= 0
        || String(p.id).toLowerCase().indexOf(needle) >= 0
        || String(p.description).toLowerCase().indexOf(needle) >= 0
    })
  }

  function validId(s) {
    s = String(s || "")
    return s.length > 0 && s.length <= 120 && /^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(s) && s.indexOf("..") < 0
  }

  function findGroup(id) {
    if (!id) return null
    for (var i = 0; i < root.groups.length; i++) {
      if (root.groups[i].id === id) return root.groups[i]
    }
    return null
  }

  function filterGroups(list, q) {
    var needle = String(q || "").trim().toLowerCase()
    if (needle === "") return list
    return list.filter(function(g) {
      return String(g.name).toLowerCase().indexOf(needle) >= 0
    })
  }

  function pluginById(id) {
    for (var i = 0; i < root.plugins.length; i++) {
      if (root.plugins[i].id === id) return root.plugins[i]
    }
    return null
  }

  function groupState(g) {
    var out = { total: 0, enabled: 0, actionable: 0, actionableEnabled: 0, busy: false, allOn: false, partial: false }
    if (!g) return out
    var ids = g.pluginIds || []
    for (var i = 0; i < ids.length; i++) {
      var p = root.pluginById(ids[i])
      if (!p) continue
      out.total++
      if (p.enabled) out.enabled++
      if (p.canDisable && p.id !== root.selfId) {
        out.actionable++
        if (p.enabled) out.actionableEnabled++
      }
      if (root.isBusy(p.id)) out.busy = true
    }
    out.allOn = out.actionable > 0 && out.actionableEnabled === out.actionable
    out.partial = out.actionableEnabled > 0 && out.actionableEnabled < out.actionable
    return out
  }

  function groupSummary(g) {
    var names = []
    var ids = g ? (g.pluginIds || []) : []
    for (var i = 0; i < ids.length; i++) {
      var p = root.pluginById(ids[i])
      if (p) names.push(String(p.name))
    }
    if (names.length === 0) return strings.t("groupEmptySummary")
    return names.join(", ")
  }

  function parseGroups(raw) {
    var data
    try { data = JSON.parse(String(raw || "{}")) } catch (e) { return [] }
    var list = Array.isArray(data) ? data : (data && Array.isArray(data.groups) ? data.groups : [])
    var out = []
    var seenIds = {}
    var seenNames = {}
    for (var i = 0; i < list.length && out.length < 40; i++) {
      var g = list[i]
      if (!g || typeof g !== "object") continue
      var id = String(g.id || "")
      if (!validId(id) || seenIds[id]) continue
      var name = String(g.name || "").replace(/\s+/g, " ").trim().slice(0, 60)
      if (name === "") continue
      var key = name.toLowerCase()
      if (seenNames[key]) continue
      var rawIds = Array.isArray(g.pluginIds) ? g.pluginIds : (Array.isArray(g.plugins) ? g.plugins : [])
      var ids = []
      for (var j = 0; j < rawIds.length && ids.length < 200; j++) {
        var pid = String(rawIds[j] || "")
        if (validId(pid) && ids.indexOf(pid) < 0) ids.push(pid)
      }
      seenIds[id] = true
      seenNames[key] = true
      out.push({ id: id, name: name, pluginIds: ids })
    }
    return out
  }

  function applyGroups(raw) {
    var text = String(raw || "")
    if (text === root.groupsRaw) {
      root.groupsLoaded = true
      if (root.groupsPendingSave) { root.groupsPendingSave = false; root.saveGroups() }
      return
    }
    root.groupsRaw = text
    root.groupsLoaded = true
    root.groups = root.parseGroups(text)
    if (root.activeGroupId !== "" && !root.activeGroup) {
      root.activeGroupId = ""
      root.groupView = "list"
      root.cursor = 0
    }
    if (root.groupsPendingSave) { root.groupsPendingSave = false; root.saveGroups() }
  }

  function saveGroups() {
    if (!root.groupsLoaded) { root.groupsPendingSave = true; return }
    var payload = { version: 1, groups: root.groups.map(function(g) {
      return { id: g.id, name: g.name, pluginIds: (g.pluginIds || []).slice() }
    }) }
    root.groupsRaw = JSON.stringify(payload, null, 2) + "\n"
    groupsFile.setText(root.groupsRaw)
  }

  function newGroupId() {
    var id
    do {
      id = "g" + Date.now().toString(36) + Math.floor(Math.random() * 1679616).toString(36)
    } while (root.findGroup(id))
    return id
  }

  function updateGroupPluginIds(groupId, ids) {
    root.groups = root.groups.map(function(g) {
      if (g.id !== groupId) return g
      return { id: g.id, name: g.name, pluginIds: ids.slice() }
    })
    root.saveGroups()
  }

  function isInGroup(g, pluginId) {
    return !!g && (g.pluginIds || []).indexOf(pluginId) >= 0
  }

  function toggleMembership(p) {
    var g = root.activeGroup
    if (!g || !p || !validId(p.id) || !p.canDisable || p.firstParty || p.id === root.selfId) return
    root.errorText = ""
    var ids = (g.pluginIds || []).slice()
    var idx = ids.indexOf(p.id)
    if (idx >= 0) ids.splice(idx, 1)
    else {
      if (ids.length >= 200) { root.errorText = strings.t("groupFull"); return }
      ids.push(p.id)
    }
    root.updateGroupPluginIds(g.id, ids)
  }

  function removeFromGroup(p) {
    var g = root.activeGroup
    if (!g || !p) return
    var ids = (g.pluginIds || []).slice()
    var idx = ids.indexOf(p.id)
    if (idx < 0) return
    root.errorText = ""
    ids.splice(idx, 1)
    root.updateGroupPluginIds(g.id, ids)
  }

  function toggleGroup(g) {
    if (!g) return
    var st = root.groupState(g)
    if (st.actionable === 0 || st.busy) return
    root.errorText = ""
    var turnOn = !st.allOn
    var ids = g.pluginIds || []
    var targets = {}
    var count = 0
    for (var i = 0; i < ids.length; i++) {
      var p = root.pluginById(ids[i])
      if (!p || !root.canToggle(p) || p.enabled === turnOn) continue
      targets[p.id] = true
      count++
    }
    if (count === 0) return
    // Flip every target at once; the queued commands confirm or revert them.
    root.plugins = root.plugins.map(function(q) {
      if (!targets[q.id]) return q
      var c = {}
      for (var k in q) c[k] = q[k]
      c.enabled = turnOn
      return c
    })
    for (var id in targets) {
      root.queueAction(id, [turnOn ? "omarchy-plugin-enable" : "omarchy-plugin-disable", id])
    }
  }

  function startCreateGroup() {
    root.errorText = ""
    root.confirmId = ""
    root.groupView = "list"
    root.activeGroupId = ""
    root.query = ""
    root.newGroupName = ""
    root.creatingGroup = true
  }

  function cancelCreateGroup() {
    root.creatingGroup = false
    root.newGroupName = ""
    root.errorText = ""
    if (root.opened) root.requestFocus()
  }

  function createGroup() {
    var name = String(root.newGroupName || "").replace(/\s+/g, " ").trim().slice(0, 60)
    if (name === "") { root.errorText = strings.t("groupNameRequired"); return }
    var lower = name.toLowerCase()
    for (var i = 0; i < root.groups.length; i++) {
      if (String(root.groups[i].name).toLowerCase() === lower) {
        root.errorText = strings.t("groupExists")
        return
      }
    }
    if (root.groups.length >= 40) { root.errorText = strings.t("tooManyGroups"); return }
    var group = { id: root.newGroupId(), name: name, pluginIds: [] }
    root.groups = root.groups.concat([group])
    root.saveGroups()
    root.creatingGroup = false
    root.newGroupName = ""
    root.errorText = ""
    root.activeGroupId = group.id
    root.groupView = "add"
    root.query = ""
    root.cursor = 0
    root.requestFocus()
  }

  function openGroup(g) {
    if (!g) return
    root.errorText = ""
    root.confirmId = ""
    root.creatingGroup = false
    root.newGroupName = ""
    root.activeGroupId = g.id
    root.groupView = "members"
    root.query = ""
    root.cursor = 0
  }

  function startAddMembers() {
    if (!root.activeGroup) return
    root.errorText = ""
    root.confirmId = ""
    root.groupView = "add"
    root.query = ""
    root.cursor = 0
  }

  function goBackFromGroup() {
    root.errorText = ""
    root.confirmId = ""
    root.query = ""
    root.cursor = 0
    if (root.groupView === "add") root.groupView = "members"
    else {
      root.groupView = "list"
      root.activeGroupId = ""
    }
  }

  function askRemoveGroup(g) {
    if (!g) return
    root.confirmId = g.id
  }

  function confirmRemoveGroup(g) {
    if (!g || root.confirmId !== g.id) return
    root.confirmId = ""
    root.errorText = ""
    root.groups = root.groups.filter(function(x) { return x.id !== g.id })
    root.saveGroups()
  }

  function reload() {
    if (loaderProc.running) { root.reloadQueued = true; return }
    loaderProc.running = true
  }

  function applyCatalog(raw) {
    var data
    try { data = JSON.parse(String(raw || "")) } catch (e) { return }
    if (!Array.isArray(data)) return
    root.plugins = data.filter(function(p) { return p && validId(p.id) })
    root.loaded = true
    // Default to Built-in when you have nothing of your own yet.
    if (root.tab === "yours" && root.yours.length === 0 && root.query === "") root.tab = "builtin"
  }

  function kindLabel(p) {
    var kinds = p.kinds || []
    if (kinds.length === 0) return ""
    var k = String(kinds[kinds.indexOf("bar-widget") >= 0 ? kinds.indexOf("bar-widget") : 0])
    var label = strings.t("kind." + k)
    return label === "kind." + k ? k : label
  }

  function tags(p) {
    var out = [kindLabel(p)]
    if (p.cloned) out.push(strings.t("tag.clone"))
    if (p.git) out.push(strings.t("tag.git"))
    if (p.linked) out.push(strings.t("tag.linked"))
    return out.filter(function(s) { return s !== "" }).join(" · ")
  }

  function isBusy(id) { return root.busyIds[id] === true }

  function setBusy(id, on) {
    var next = {}
    for (var k in root.busyIds) if (root.busyIds[k]) next[k] = true
    if (on) next[id] = true
    else delete next[id]
    root.busyIds = next
  }

  // ---- actions -------------------------------------------------------------

  function queueAction(id, command) {
    root.setBusy(id, true)
    root.actionQueue = root.actionQueue.concat([{ id: id, command: command }])
    root.runNextAction()
  }

  function runNextAction() {
    if (actionProc.running || root.actionQueue.length === 0) return
    var next = root.actionQueue[0]
    root.actionQueue = root.actionQueue.slice(1)
    actionProc.currentId = next.id
    actionProc.command = next.command
    actionProc.running = true
  }

  function canToggle(p) {
    return p && p.canDisable && p.id !== root.selfId && !root.isBusy(p.id)
  }

  function toggleRow(p) {
    if (!canToggle(p) || !validId(p.id)) return
    root.errorText = ""
    var turnOn = !p.enabled
    // Flip it at once; the reload after the command confirms or reverts it.
    root.plugins = root.plugins.map(function(q) {
      if (q.id !== p.id) return q
      var c = {}
      for (var k in q) c[k] = q[k]
      c.enabled = turnOn
      return c
    })
    queueAction(p.id, [turnOn ? "omarchy-plugin-enable" : "omarchy-plugin-disable", p.id])
  }

  function canRemove(p) {
    return p && !p.firstParty && validId(p.dir) && p.id !== root.selfId && !root.isBusy(p.id)
  }

  function askRemove(p) {
    if (canRemove(p)) root.confirmId = p.id
  }

  function confirmRemove(p) {
    if (!canRemove(p) || root.confirmId !== p.id) return
    root.confirmId = ""
    root.errorText = ""
    queueAction(p.id, ["omarchy-plugin-remove", p.dir, "--yes"])
  }

  // Add and update run in a terminal: add asks for the URL, and update shows
  // the incoming diff for you to accept before anything changes.
  function addPlugin() {
    Quickshell.execDetached([root.terminalLauncher, "omarchy-plugin-add"])
    root.close()
  }

  function updatePlugin(p) {
    if (p && !(p.git && validId(p.dir))) return
    Quickshell.execDetached(p ? [root.terminalLauncher, "omarchy-plugin-update", p.dir]
                              : [root.terminalLauncher, "omarchy-plugin-update"])
    root.close()
  }

  // ---- keyboard ------------------------------------------------------------

  function moveCursor(dy) {
    if (root.rows.length === 0) return
    root.confirmId = ""
    root.cursor = Math.max(0, Math.min(root.rows.length - 1, root.cursor + dy))
  }

  function moveTab(dir, wrap) {
    var values = root.tabValues
    var i = values.indexOf(root.tab)
    if (i < 0) i = 0
    var next = i + dir
    if (wrap) next = ((next % values.length) + values.length) % values.length
    else next = Math.max(0, Math.min(values.length - 1, next))
    root.tab = values[next]
  }

  function switchTab() {
    root.moveTab(1, true)
  }

  function cursorRow() {
    return root.rows.length > 0 ? root.rows[root.cursor] : null
  }

  function activateCursor() {
    var item = cursorRow()
    if (!item) return
    if (root.tab === "groups") {
      if (root.groupView === "list") {
        if (root.confirmId === item.id) root.confirmRemoveGroup(item)
        else root.toggleGroup(item)
      } else if (root.groupView === "members") {
        root.toggleRow(item)
      } else if (root.groupView === "add") {
        root.toggleMembership(item)
      }
      return
    }
    if (root.confirmId === item.id) root.confirmRemove(item)
    else root.toggleRow(item)
  }

  function handleEscape() {
    if (root.confirmId !== "") root.confirmId = ""
    else if (root.query !== "") root.query = ""
    else if (root.creatingGroup) root.cancelCreateGroup()
    else if (root.tab === "groups" && root.groupView !== "list") root.goBackFromGroup()
    else root.close()
  }

  function heroTitle() {
    if (root.tab !== "groups") return strings.t("title")
    if (root.groupView === "list") return strings.t("groupsTitle")
    var g = root.activeGroup
    if (!g) return strings.t("groupsTitle")
    return root.groupView === "add" ? strings.t("addToGroup").arg(g.name) : g.name
  }

  function heroMeta() {
    if (root.tab !== "groups") {
      return strings.t("meta").arg(Commons.I18n.formatNumber(root.enabledCount)).arg(Commons.I18n.formatNumber(root.yours.length))
    }
    if (root.groupView === "list") {
      return strings.tn("groupsCount", root.groups.length).arg(Commons.I18n.formatNumber(root.groups.length))
    }
    if (!root.activeGroup) return ""
    var st = root.activeGroupState
    if (root.groupView === "add") return strings.t("addToGroupMeta").arg(Commons.I18n.formatNumber(st.total))
    if (st.total === 0) return strings.t("groupEmptyMeta")
    return strings.t("groupMeta").arg(Commons.I18n.formatNumber(st.enabled)).arg(Commons.I18n.formatNumber(st.total))
  }

  function hintText() {
    if (root.tab === "groups") {
      if (root.groupView === "members") return strings.t("hintGroupMembers")
      if (root.groupView === "add") return strings.t("hintGroupAdd")
      return strings.t("hintGroups")
    }
    return strings.t("hint")
  }

  function searchPlaceholder() {
    if (root.tab === "groups" && root.groupView === "list") return strings.t("searchGroups")
    if (root.tab === "groups" && root.groupView === "members") return strings.t("searchGroup")
    return strings.t("search")
  }

  function emptyTitle() {
    if (!root.loaded) return strings.t("loading")
    if (root.query !== "") return strings.t("noMatch").arg(root.query)
    if (root.tab === "groups") {
      if (root.groupView === "members") return strings.t("emptyGroupMembers")
      if (root.groupView === "add") return ""
      return strings.t("emptyGroupsTitle")
    }
    return root.tab === "yours" ? strings.t("emptyYours") : ""
  }

  function emptyHint() {
    if (!root.loaded || root.query !== "") return ""
    if (root.tab === "groups") {
      if (root.groupView === "list") return strings.t("emptyGroupHint")
      if (root.groupView === "members") return strings.t("emptyGroupMembersHint")
      return ""
    }
    return root.tab === "yours" ? strings.t("emptyYoursHint") : ""
  }

  // ---- processes -----------------------------------------------------------

  Process {
    id: loaderProc
    command: ["bash", root.catalogScript]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyCatalog(text)
    }
    onExited: {
      if (root.reloadQueued) {
        root.reloadQueued = false
        Qt.callLater(root.reload)
      }
    }
  }

  Process {
    id: actionProc
    property string currentId: ""
    property string stderrText: ""
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: actionProc.stderrText = String(text || "").trim()
    }
    onExited: function(code) {
      var id = actionProc.currentId
      if (code !== 0) {
        var detail = actionProc.stderrText.split("\n")[0].slice(0, 200)
        root.errorText = detail !== "" ? detail : strings.t("failed").arg(id)
      }
      root.setBusy(id, false)
      actionProc.currentId = ""
      actionProc.stderrText = ""
      if (root.actionQueue.length > 0) root.runNextAction()
      else root.reload()
    }
  }

  FileView {
    id: groupsFile
    path: root.groupsPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: root.applyGroups(text())
    onLoadFailed: root.applyGroups("")
    onFileChanged: reload()
  }

  Connections {
    target: root.bar
    ignoreUnknownSignals: true
    function onActivePopoutChanged() {
      if (root.opened && root.bar && root.bar.activePopout !== root) root.close()
    }
  }

  // ---- bar icon ------------------------------------------------------------

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{F06A5}"
    slotSize: Style.bar.statusSlot
    tooltipText: root.opened ? "" : strings.t("tooltip")
    onPressed: function(b) {
      if (b === Qt.LeftButton) root.toggle()
    }
  }

  // ---- panel ---------------------------------------------------------------

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(500))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      id: keys
      anchors.fill: parent
      implicitHeight: body.implicitHeight
      blocked: searchInput.activeFocus || (root.creatingGroup && newGroupInput.activeFocus)

      onMoveRequested: function(dx, dy) {
        if (dy !== 0) root.moveCursor(dy)
        else if (dx !== 0) {
          if (root.tab === "groups" && root.groupView !== "list") {
            if (dx < 0) root.goBackFromGroup()
          } else {
            root.moveTab(dx > 0 ? 1 : -1, false)
          }
        }
      }
      onReturnRequested: {
        if (root.tab === "groups" && root.groupView === "list" && root.confirmId === "") {
          var g = root.cursorRow()
          if (g) {
            root.enterHandled = true
            root.openGroup(g)
          }
        }
      }
      onActivateRequested: {
        if (root.enterHandled) {
          root.enterHandled = false
          return
        }
        root.activateCursor()
      }
      onDeleteRequested: {
        var item = root.cursorRow()
        if (!item) return
        if (root.tab === "groups") {
          if (root.groupView === "list") {
            if (root.confirmId === item.id) root.confirmRemoveGroup(item)
            else root.askRemoveGroup(item)
          } else if (root.groupView === "members") {
            root.removeFromGroup(item)
          } else if (root.groupView === "add") {
            root.toggleMembership(item)
          }
          return
        }
        if (root.confirmId === item.id) root.confirmRemove(item)
        else root.askRemove(item)
      }
      onCloseRequested: root.handleEscape()
      onTabRequested: function(dir) { root.moveTab(dir || 1, true) }
      onTextKey: function(t, modifiers) {
        if (root.tab === "groups") {
          if (root.groupView === "list") {
            if (t === "n" || t === "+") { root.startCreateGroup(); return }
          } else if (root.groupView === "members") {
            if (t === "a" || t === "+") { root.startAddMembers(); return }
            if (t === "t") { root.toggleGroup(root.activeGroup); return }
          }
        } else if (t === "+") {
          root.addPlugin()
          return
        }
        if (t === "/") { searchInput.forceActiveFocus(); return }
        if (/^[A-Za-z0-9.\- ]$/.test(t)) {
          root.query = root.query + t
          searchInput.forceActiveFocus()
        }
      }

      Connections {
        target: root
        function onOpenedChanged() { if (root.opened) keys.forceActiveFocus() }
        function onRequestFocus() { if (root.opened) keys.forceActiveFocus() }
      }

      Column {
        id: body
        width: parent.width
        spacing: Style.space(12)

        PanelHero {
          width: parent.width
          title: root.heroTitle()
          meta: root.heroMeta()
          foreground: root.foreground
          fontFamily: root.fontFamily

          iconComponent: Component {
            Text {
              textFormat: Text.PlainText
              text: root.tab === "groups" ? "\u{F024B}" : "\u{F06A5}"
              color: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
          }

          trailingControl: Component {
            Row {
              spacing: Style.space(6)
              PanelActionButton {
                visible: root.tab === "groups" && root.groupView !== "list"
                iconText: "\u{F004D}"
                tooltipText: strings.t("back")
                foreground: root.foreground
                fontFamily: root.fontFamily
                bordered: true
                onClicked: root.goBackFromGroup()
              }
              ToggleSwitch {
                visible: root.tab === "groups" && root.groupView !== "list"
                anchors.verticalCenter: parent.verticalCenter
                checked: root.activeGroupState.allOn
                busy: root.activeGroupState.busy
                interactive: root.activeGroupState.actionable > 0 && !root.activeGroupState.busy
                cursorRing: false
                foreground: root.foreground
                accent: root.accent
                opacity: root.activeGroupState.actionable > 0 ? 1 : 0.4
                onToggled: root.toggleGroup(root.activeGroup)
              }
              PanelActionButton {
                visible: root.tab !== "groups" && root.anyGit
                iconText: "\u{F06B0}"
                tooltipText: strings.t("updateAll")
                foreground: root.foreground
                fontFamily: root.fontFamily
                bordered: true
                onClicked: root.updatePlugin(null)
              }
              PanelActionButton {
                visible: root.tab !== "groups"
                iconText: "\u{F0415}"
                tooltipText: strings.t("add")
                foreground: root.foreground
                fontFamily: root.fontFamily
                bordered: true
                onClicked: root.addPlugin()
              }
              PanelActionButton {
                visible: root.tab === "groups" && root.groupView === "list"
                iconText: "\u{F0257}"
                tooltipText: strings.t("newGroup")
                foreground: root.foreground
                fontFamily: root.fontFamily
                bordered: true
                onClicked: root.startCreateGroup()
              }
            }
          }
        }

        // Tabs and search
        Item {
          width: parent.width
          height: Math.max(tabs.implicitHeight, searchBox.height)

          ButtonGroup {
            id: tabs
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            foreground: root.foreground
            fontFamily: root.fontFamily
            focusable: false
            value: root.tab
            options: [
              { value: "yours", label: strings.t("tab.yours") + "  " + Commons.I18n.formatNumber(root.yours.length) },
              { value: "builtin", label: strings.t("tab.builtin") + "  " + Commons.I18n.formatNumber(root.builtin.length) },
              { value: "groups", label: strings.t("tab.groups") + "  " + Commons.I18n.formatNumber(root.groups.length) }
            ]
            onChanged: function(v) { root.tab = v }
          }

          Rectangle {
            id: searchBox
            anchors.right: parent.right
            anchors.left: tabs.right
            anchors.leftMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            height: Style.spacing.controlHeight
            radius: Style.cornerRadius
            color: Commons.Util.alpha(root.foreground, searchInput.activeFocus ? 0.10 : 0.05)
            border.width: Math.max(1, Style.space(1))
            border.color: searchInput.activeFocus ? root.accent : Commons.Util.alpha(root.foreground, 0.12)
            Behavior on color { ColorAnimation { duration: Style.duration(120) } }

            Text {
              id: searchGlyph
              textFormat: Text.PlainText
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              text: "\u{F0349}"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.icon
            }

            TextInput {
              id: searchInput
              anchors.left: searchGlyph.right
              anchors.leftMargin: Style.space(6)
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              clip: true
              text: root.query
              color: root.foreground
              selectionColor: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              maximumLength: 64
              onTextEdited: root.query = text

              Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Escape) {
                  if (root.query !== "") root.query = ""
                  else keys.forceActiveFocus()
                  event.accepted = true
                } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Up
                           || event.key === Qt.Key_Return || event.key === Qt.Key_Enter
                           || event.key === Qt.Key_Tab) {
                  keys.forceActiveFocus()
                  if (event.key === Qt.Key_Up) root.moveCursor(-1)
                  if (event.key === Qt.Key_Tab) root.moveTab((event.modifiers & Qt.ShiftModifier) ? -1 : 1, true)
                  event.accepted = true
                }
              }

              Text {
                textFormat: Text.PlainText
                anchors.fill: parent
                verticalAlignment: Text.AlignVCenter
                visible: searchInput.text === ""
                text: root.searchPlaceholder()
                color: root.faint
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                elide: Text.ElideRight
              }
            }
          }
        }

        // Error banner
        Rectangle {
          width: parent.width
          visible: root.errorText !== ""
          height: visible ? errorLabel.implicitHeight + Style.space(12) : 0
          radius: Style.cornerRadius
          color: Commons.Util.alpha(root.urgent, 0.15)

          Text {
            id: errorLabel
            textFormat: Text.PlainText
            anchors.fill: parent
            anchors.margins: Style.space(6)
            verticalAlignment: Text.AlignVCenter
            text: root.errorText
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
            maximumLineCount: 3
            elide: Text.ElideRight
          }
        }

        // List or empty state
        Item {
          id: listArea
          width: parent.width
          readonly property int contentHeight: root.rows.length > 0
            ? Math.min(root.rows.length, root.maxRows) * root.rowHeight
            : root.rowHeight * 1.6
          height: contentHeight + (root.creatingGroup ? root.rowHeight : 0)

          // Inline "new group" row
          Item {
            id: createRow
            visible: root.creatingGroup
            width: parent.width
            height: visible ? root.rowHeight : 0
            onVisibleChanged: if (visible) Qt.callLater(function() { newGroupInput.forceActiveFocus() })

            TextField {
              id: newGroupInput
              anchors.left: parent.left
              anchors.leftMargin: Style.space(4)
              anchors.right: createButtons.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              height: Style.spacing.controlHeight
              foreground: root.foreground
              accent: root.accent
              font.family: root.fontFamily
              placeholderText: strings.t("groupNamePlaceholder")
              maximumLength: 60
              text: root.newGroupName
              onTextChanged: {
                if (text !== root.newGroupName) {
                  root.newGroupName = text
                  if (root.errorText !== "") root.errorText = ""
                }
              }
              Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  root.createGroup()
                  event.accepted = true
                } else if (event.key === Qt.Key_Escape) {
                  root.cancelCreateGroup()
                  event.accepted = true
                }
              }
            }

            Row {
              id: createButtons
              anchors.right: parent.right
              anchors.rightMargin: Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)
              Button {
                text: strings.t("create")
                active: true
                foreground: root.foreground
                fontFamily: root.fontFamily
                fontSize: Style.font.bodySmall
                bordered: true
                onClicked: root.createGroup()
              }
              Button {
                text: strings.t("cancel")
                foreground: root.foreground
                fontFamily: root.fontFamily
                fontSize: Style.font.bodySmall
                bordered: true
                onClicked: root.cancelCreateGroup()
              }
            }
          }

          Item {
            id: contentArea
            anchors.top: createRow.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom

            Column {
              anchors.centerIn: parent
              spacing: Style.space(4)
              visible: root.rows.length === 0

              Text {
                textFormat: Text.PlainText
                anchors.horizontalCenter: parent.horizontalCenter
                text: root.emptyTitle()
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              Text {
                textFormat: Text.PlainText
                anchors.horizontalCenter: parent.horizontalCenter
                visible: text !== ""
                text: root.emptyHint()
                color: root.faint
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            // Groups list
            ListView {
              id: groupList
              anchors.fill: parent
              visible: root.groupRows.length > 0 && root.tab === "groups" && root.groupView === "list"
              clip: true
              model: root.groupRows
              currentIndex: root.cursor
              boundsBehavior: Flickable.StopAtBounds
              highlightFollowsCurrentItem: false
              interactive: contentHeight > height
              ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
              onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

              delegate: Item {
                id: gRow
                required property var modelData
                required property int index
                readonly property var g: modelData
                readonly property bool current: index === root.cursor
                readonly property bool confirming: root.confirmId === g.id
                readonly property var st: root.groupState(g)

                width: groupList.width
                height: root.rowHeight

                Rectangle {
                  anchors.fill: parent
                  anchors.topMargin: Style.space(1)
                  anchors.bottomMargin: Style.space(1)
                  radius: Style.cornerRadius
                  color: gRow.confirming ? Commons.Util.alpha(root.urgent, 0.12)
                    : gRow.current ? Commons.Util.alpha(root.foreground, 0.08)
                    : "transparent"
                  Behavior on color { ColorAnimation { duration: Style.duration(120) } }
                }

                MouseArea {
                  id: groupMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  acceptedButtons: Qt.LeftButton
                  onEntered: if (root.cursor !== gRow.index) { root.cursor = gRow.index; if (!gRow.confirming) root.confirmId = "" }
                  onClicked: {
                    root.cursor = gRow.index
                    if (!gRow.confirming) root.openGroup(gRow.g)
                  }
                }

                Text {
                  id: groupGlyph
                  textFormat: Text.PlainText
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(10)
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(20)
                  horizontalAlignment: Text.AlignHCenter
                  text: "\u{F024B}"
                  color: gRow.st.allOn ? root.accent : gRow.st.partial ? root.foreground : root.faint
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.iconLarge
                  Behavior on color { ColorAnimation { duration: Style.duration(150) } }
                }

                Column {
                  anchors.left: groupGlyph.right
                  anchors.leftMargin: Style.space(10)
                  anchors.right: groupTrailing.left
                  anchors.rightMargin: Style.space(10)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(2)

                  Row {
                    width: parent.width
                    spacing: Style.space(8)

                    Text {
                      id: groupNameText
                      textFormat: Text.PlainText
                      width: Math.min(implicitWidth, parent.width - groupTagText.implicitWidth - parent.spacing)
                      text: gRow.g.name
                      color: gRow.st.allOn ? root.foreground : root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: true
                      elide: Text.ElideRight
                    }
                    Text {
                      id: groupTagText
                      textFormat: Text.PlainText
                      anchors.baseline: groupNameText.baseline
                      text: gRow.st.total === 0
                        ? strings.tn("groupPluginCount", 0).arg(Commons.I18n.formatNumber(0))
                        : strings.t("groupMeta").arg(Commons.I18n.formatNumber(gRow.st.enabled)).arg(Commons.I18n.formatNumber(gRow.st.total))
                      color: root.faint
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }

                  Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    text: root.groupSummary(gRow.g)
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    elide: Text.ElideRight
                    maximumLineCount: 1
                  }
                }

                Row {
                  id: groupTrailing
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(6)

                  Text {
                    textFormat: Text.PlainText
                    visible: gRow.confirming
                    anchors.verticalCenter: parent.verticalCenter
                    text: strings.t("removeGroupConfirm")
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }
                  Button {
                    visible: gRow.confirming
                    anchors.verticalCenter: parent.verticalCenter
                    text: strings.t("cancel")
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    bordered: true
                    onClicked: root.confirmId = ""
                  }
                  Button {
                    visible: gRow.confirming
                    anchors.verticalCenter: parent.verticalCenter
                    text: strings.t("remove")
                    active: true
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    bordered: true
                    onClicked: root.confirmRemoveGroup(gRow.g)
                  }

                  PanelActionButton {
                    visible: !gRow.confirming && gRow.current
                    opacity: gRow.current ? 1 : 0
                    enabled: gRow.current
                    anchors.verticalCenter: parent.verticalCenter
                    iconText: "\u{F01B4}"
                    tooltipText: strings.t("removeGroup")
                    foreground: root.foreground
                    hoverColor: root.urgent
                    fontFamily: root.fontFamily
                    onClicked: root.askRemoveGroup(gRow.g)
                    Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
                  }

                  ToggleSwitch {
                    visible: !gRow.confirming
                    anchors.verticalCenter: parent.verticalCenter
                    checked: gRow.st.allOn
                    busy: gRow.st.busy
                    interactive: gRow.st.actionable > 0 && !gRow.st.busy
                    opacity: gRow.st.actionable > 0 ? 1 : 0.4
                    cursorRing: false
                    foreground: root.foreground
                    accent: root.accent
                    onToggled: root.toggleGroup(gRow.g)
                  }
                }
              }
            }

            // Plugins list: Yours, Built-in, group members, add-to-group picker
            ListView {
              id: list
              anchors.fill: parent
              visible: root.pluginRows.length > 0 && !(root.tab === "groups" && root.groupView === "list")
              clip: true
              model: root.pluginRows
              currentIndex: root.cursor
              boundsBehavior: Flickable.StopAtBounds
              highlightFollowsCurrentItem: false
              interactive: contentHeight > height
              ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
              onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

              delegate: Item {
                id: row
                required property var modelData
                required property int index
                readonly property var p: modelData
                readonly property bool current: index === root.cursor
                readonly property bool addMode: root.tab === "groups" && root.groupView === "add"
                readonly property bool memberMode: root.tab === "groups" && root.groupView === "members"
                readonly property bool confirming: !addMode && !memberMode && root.confirmId === p.id
                readonly property bool busy: root.isBusy(p.id)
                readonly property bool isSelf: p.id === root.selfId
                readonly property bool inGroup: root.isInGroup(root.activeGroup, p.id)

                width: list.width
                height: root.rowHeight

                Rectangle {
                  anchors.fill: parent
                  anchors.topMargin: Style.space(1)
                  anchors.bottomMargin: Style.space(1)
                  radius: Style.cornerRadius
                  color: row.confirming ? Commons.Util.alpha(root.urgent, 0.12)
                    : row.current ? Commons.Util.alpha(root.foreground, 0.08)
                    : "transparent"
                  Behavior on color { ColorAnimation { duration: Style.duration(120) } }
                }

                MouseArea {
                  id: rowMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  acceptedButtons: Qt.LeftButton
                  onEntered: if (root.cursor !== row.index) { root.cursor = row.index; if (!row.confirming) root.confirmId = "" }
                  onClicked: {
                    root.cursor = row.index
                    if (row.addMode) root.toggleMembership(row.p)
                  }
                }

                Text {
                  id: glyph
                  textFormat: Text.PlainText
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(10)
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(20)
                  horizontalAlignment: Text.AlignHCenter
                  text: row.p.enabled ? "\u{F0431}" : "\u{F0A66}"
                  color: row.p.enabled ? root.accent : root.faint
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.iconLarge
                  Behavior on color { ColorAnimation { duration: Style.duration(150) } }
                }

                Column {
                  anchors.left: glyph.right
                  anchors.leftMargin: Style.space(10)
                  anchors.right: trailing.left
                  anchors.rightMargin: Style.space(10)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(2)

                  Row {
                    width: parent.width
                    spacing: Style.space(8)

                    Text {
                      id: nameText
                      textFormat: Text.PlainText
                      width: Math.min(implicitWidth, parent.width - tagText.implicitWidth - parent.spacing)
                      text: row.p.name
                      color: row.p.enabled ? root.foreground : root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: true
                      elide: Text.ElideRight
                    }
                    Text {
                      id: tagText
                      textFormat: Text.PlainText
                      anchors.baseline: nameText.baseline
                      text: row.isSelf ? strings.t("thisPanel") : root.tags(row.p)
                      color: root.faint
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }

                  Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    visible: text !== ""
                    text: row.p.description
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    elide: Text.ElideRight
                    maximumLineCount: 1
                  }
                }

                Row {
                  id: trailing
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(6)

                  // Inline remove confirmation (plugin list only)
                  Text {
                    textFormat: Text.PlainText
                    visible: row.confirming
                    anchors.verticalCenter: parent.verticalCenter
                    text: strings.t("removeConfirm")
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }
                  Button {
                    visible: row.confirming
                    anchors.verticalCenter: parent.verticalCenter
                    text: strings.t("cancel")
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    bordered: true
                    onClicked: root.confirmId = ""
                  }
                  Button {
                    visible: row.confirming
                    anchors.verticalCenter: parent.verticalCenter
                    text: strings.t("remove")
                    active: true
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    bordered: true
                    onClicked: root.confirmRemove(row.p)
                  }

                  // Row actions, shown for the row under the cursor (plugin lists)
                  PanelActionButton {
                    visible: !row.confirming && !row.addMode && !row.memberMode && row.p.git && root.canRemove(row.p)
                    opacity: row.current ? 1 : 0
                    enabled: row.current
                    anchors.verticalCenter: parent.verticalCenter
                    iconText: "\u{F06B0}"
                    tooltipText: strings.t("update")
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    onClicked: root.updatePlugin(row.p)
                    Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
                  }
                  PanelActionButton {
                    visible: !row.confirming && !row.addMode && !row.memberMode && root.canRemove(row.p)
                    opacity: row.current ? 1 : 0
                    enabled: row.current
                    anchors.verticalCenter: parent.verticalCenter
                    iconText: "\u{F01B4}"
                    tooltipText: strings.t("remove")
                    foreground: root.foreground
                    hoverColor: root.urgent
                    fontFamily: root.fontFamily
                    onClicked: root.askRemove(row.p)
                    Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
                  }

                  // Remove from group (member view)
                  PanelActionButton {
                    visible: !row.confirming && row.memberMode
                    opacity: row.current ? 1 : 0
                    enabled: row.current
                    anchors.verticalCenter: parent.verticalCenter
                    iconText: "\u{F0156}"
                    tooltipText: strings.t("removeFromGroup")
                    foreground: root.foreground
                    hoverColor: root.urgent
                    fontFamily: root.fontFamily
                    onClicked: root.removeFromGroup(row.p)
                    Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
                  }

                  // Membership checkbox (add-to-group view)
                  Text {
                    visible: row.addMode
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.inGroup ? "\u{F0132}" : "\u{F012E}"
                    color: row.inGroup ? root.accent : root.faint
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.iconLarge
                    Behavior on color { ColorAnimation { duration: Style.duration(150) } }
                  }

                  ToggleSwitch {
                    visible: !row.confirming && !row.addMode
                    anchors.verticalCenter: parent.verticalCenter
                    checked: row.p.enabled
                    busy: row.busy
                    interactive: root.canToggle(row.p)
                    opacity: row.isSelf ? 0.4 : 1
                    cursorRing: false
                    foreground: root.foreground
                    accent: root.accent
                    onToggled: root.toggleRow(row.p)
                  }
                }
              }
            }
          }
        }
        PanelSeparator { foreground: root.foreground }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          horizontalAlignment: Text.AlignHCenter
          text: root.hintText()
          color: root.faint
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }
    }
  }
}
