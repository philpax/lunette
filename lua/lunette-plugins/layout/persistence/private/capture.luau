-- Captures and restores panel arrangements through service contracts.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local migration = require '@lunette-contracts/arrangement-migration'
local panelsContract = require '@lunette-contracts/panels'
local rulesContract = require '@lunette-contracts/rules'
local tagsContract = require '@lunette-contracts/tags'
local vocabulary = require '@lunette-contracts/vocabulary'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local format = require './format'
local slots = require './slots'
local titles = require './titles'

local arrangement = {}

type Entry = format.Entry
type NativeId =
  { read kind: 'window', read appId: string, read slot: number }
  | { read kind: 'monitor', read key: string, read slot: number }

function arrangement.slotKey(kind: string, key: string, slot: number): string
  return kind .. '\0' .. key .. '\0' .. slot
end

function arrangement.slotsFor(file: format.File): { [string]: Entry }
  local available: { [string]: Entry } = {}
  for _, entry in ipairs(file.entries) do
    available[arrangement.slotKey(entry.kind, entry.key, entry.slot)] = entry
  end
  return available
end

-- The size in metres that an entry without a content size gives a window: the saved dimension that the window's content
-- fills first, so the window fits the saved footprint in its own shape. The window that saved the slot can have had
-- another shape, because slots tell the windows of one application apart only by the order in which they opened.
local function footprint(entry: Entry, window: lunette.Window): (number?, number?)
  local width, height = entry.width, entry.height
  if not width or not height then
    return width, height
  end
  local across, down = window.width, window.height
  local narrower = vocabulary.positiveSize(across)
    and vocabulary.positiveSize(down)
    and (across :: number) / (down :: number) < width / height
  if narrower then
    return nil, height
  end
  return width, nil
end

-- Resolves saved window properties without assigning a slot.
function arrangement.answer(
  available: { [string]: Entry },
  held: slots.Slots,
  window: lunette.Window
): rulesContract.Properties?
  local identity = held:key { kind = 'window', source = window }
  local slot = identity and held:slotFor(window)
  if not identity or not slot then
    return nil
  end
  local entry = available[arrangement.slotKey('window', identity, slot)]
  if not entry then
    return nil
  end
  local width, height = footprint(entry, window)
  if entry.title and held:fresh(window) then
    -- The entry belongs to a window that can be recognised, and this one can be another. It takes the place and the size in
    -- metres for now. Its client keeps its own content size, which the other window's would replace for good.
    return { pose = entry.pose, width = width, height = height }
  end
  local contentWidth, contentHeight, density = entry.contentWidth, entry.contentHeight, entry.density
  -- Withheld legacy tags do not override configured window tags.
  local names = if entry.legacyTags and #entry.tags == 0 then nil else entry.tags
  if contentWidth and contentHeight and density then
    -- The panel asks the client for its saved content size, and the saved density determines its size in metres.
    return {
      pose = entry.pose,
      width = contentWidth / density,
      height = contentHeight / density,
      contentWidth = contentWidth,
      contentHeight = contentHeight,
      tags = names,
    }
  end
  return { pose = entry.pose, width = width, height = height, tags = names }
end

-- The slot that identifies a panel's saved entry. Windows keep a held slot; monitors take their ordinal among the
-- live panels of the same identity, in service order, so two mirrors of one key get distinct entries. The arrangement
-- and the properties store both use this, so a save cannot put two mirrors on one slot.
function arrangement.slotOf(held: slots.Slots, panels: panelsContract.Service, target: panelsContract.Panel): number?
  if target.dead then
    return nil
  end
  local key = held:key(target)
  if not key then
    return nil
  end
  if target.kind == 'window' then
    return held:hold(target.source)
  end
  local slot = 0
  for _, other in ipairs(panels:all()) do
    if not other.dead and other.kind == 'monitor' and held:key(other) == key then
      slot += 1
      if other == target then
        return slot
      end
    end
  end
  return nil
end

-- Describes a panel, also one whose window closed, which keeps its last title and properties. `before` is the slot's
-- earlier entry.
local function describe(
  target: panelsContract.Panel,
  key: string,
  slot: number,
  names: { string },
  before: Entry?
): Entry
  local title: string?, workspace: string? = nil, nil
  if target.kind == 'window' then
    -- A window that shows a new tab or a page that loads keeps what the page before it saved, so that its size and its
    -- workspace still bring it back. The slot's entry has a title only while it belongs to this window.
    title = titles.fingerprint(target.source.title, key) or (if before then before.title else nil)
    local kept = if title then target.source:getProperty(vocabulary.WORKSPACE_PROPERTY) else nil
    workspace = if type(kept) == 'string' then kept else nil
  end
  -- A panel set to a density by resize or restore keeps its content size, and so does a window that can be recognised,
  -- because its entry applies to that window alone. Other panels keep their size in metres.
  local pose, width, height = target.pose, target.width, target.height
  local contentWidth, contentHeight = target.contentWidth, target.contentHeight
  local density = target.density
    or (if title and contentWidth and vocabulary.positiveSize(width) then contentWidth / width else nil)
  local awaited = target:awaited()
  if awaited then
    -- The client has yet to answer, so the panel's sizes and its pose do not belong together. What was asked does.
    pose, width, height = awaited.pose, awaited.width, awaited.height
    contentWidth, contentHeight = awaited.contentWidth, awaited.contentHeight
    density = contentWidth / width
  end
  local atDensity = density ~= nil and contentWidth ~= nil and contentHeight ~= nil
  return {
    kind = target.kind,
    key = key,
    slot = slot,
    pose = vocabulary.encodePose(pose),
    width = width,
    height = height,
    contentWidth = if atDensity then contentWidth else nil,
    contentHeight = if atDensity then contentHeight else nil,
    density = if atDensity then density else nil,
    tags = names,
    title = title,
    workspace = workspace,
  }
end

function arrangement.capturePanel(
  held: slots.Slots,
  panels: panelsContract.Service,
  tags: tagsContract.Service,
  target: panelsContract.Panel,
  available: { [string]: Entry }
): Entry?
  if target.dead then
    return nil
  end
  local key = held:key(target)
  local slot = arrangement.slotOf(held, panels, target)
  if not key or not slot then
    return nil
  end
  local names: { string } = {}
  for _, existing in ipairs(tags:all()) do
    if existing:has(target) then
      names[#names + 1] = existing.name
    end
  end
  return describe(target, key, slot, names, available[arrangement.slotKey(target.kind, key, slot)])
end

-- The entry of a window that closed. Its panel has left its tags, so they come from the slot's last capture.
function arrangement.closed(file: format.File, target: panelsContract.Panel, key: string, slot: number): Entry
  local before = arrangement.slotsFor(file)[arrangement.slotKey('window', key, slot)]
  return describe(target, key, slot, if before then table.clone(before.tags) else {}, before)
end

-- Whether a window that can be recognised shows another page, or is in another workspace, than its slot's entry says. A
-- title that does not tell the window apart is no other page, because a page has one for a moment while it loads.
function arrangement.outdated(
  available: { [string]: Entry },
  window: lunette.Window,
  key: string,
  slot: number
): boolean
  local entry = available[arrangement.slotKey('window', key, slot)]
  local title = titles.fingerprint(window.title, key) or (if entry then entry.title else nil)
  if not title then
    return false
  end
  local workspace = window:getProperty(vocabulary.WORKSPACE_PROPERTY)
  return entry == nil
    or entry.title ~= title
    or entry.workspace ~= (if type(workspace) == 'string' then workspace else nil)
end

-- Forgets what recognises the windows of the given entries. Their slots keep the placement.
function arrangement.forget(file: format.File, forgotten: { Entry }): format.File
  local entries = table.clone(file.entries)
  for _, entry in forgotten do
    local index = table.find(entries, entry)
    if index then
      local updated = table.clone(entry)
      updated.title, updated.workspace = nil, nil
      entries[index] = updated
    end
  end
  return { entries = entries }
end

function arrangement.panelId(held: slots.Slots, panels: panelsContract.Service, target: panelsContract.Panel): NativeId?
  local key = held:key(target)
  local slot = key and arrangement.slotOf(held, panels, target)
  if not key or not slot then
    return nil
  end
  if target.kind == 'window' then
    return { kind = 'window', appId = key, slot = slot }
  end
  return { kind = 'monitor', key = key, slot = slot }
end

function arrangement.legacyEntries(file: format.File): { migration.LegacyEntry }
  local legacy: { migration.LegacyEntry } = {}
  for _, entry in file.entries do
    if entry.legacyTags then
      table.insert(
        legacy,
        { kind = entry.kind, key = entry.key, slot = entry.slot, tags = table.clone(entry.legacyTags) }
      )
    end
  end
  return legacy
end

function arrangement.workspaceMigration(file: format.File, workspaceTags: { string }): format.File
  local stripped: { [string]: boolean } = {}
  for _, name in workspaceTags do
    stripped[name] = true
  end
  local entries: { Entry } = {}
  for index, entry in file.entries do
    local names = entry.legacyTags
    local updated = table.clone(entry)
    if names then
      updated.tags = table.clone(entry.tags)
      for _, name in names do
        if not stripped[name] and not table.find(entry.tags, name) then
          table.insert(updated.tags, name)
        end
      end
      updated.legacyTags = nil
    end
    updated.locked = nil
    entries[index] = updated
  end
  return { entries = entries }
end

function arrangement.applyTags(
  context: plugin.Context,
  tags: tagsContract.Service,
  target: panelsContract.Panel,
  entry: Entry
): ()
  for _, name in ipairs(entry.tags) do
    local found = tags:hold(context, { name = name })
    found:add(context, target)
  end
end

-- `borrows` tells whether a window occupies the slot of another window that can still come back, whose entry stays.
function arrangement.capture(
  held: slots.Slots,
  panels: panelsContract.Service,
  tags: tagsContract.Service,
  file: format.File,
  borrows: (lunette.Window) -> boolean
): format.File
  local available = arrangement.slotsFor(file)
  local entries: { Entry } = {}
  for _, target in ipairs(panels:all()) do
    if not target.dead and not (target.kind == 'window' and borrows(target.source)) then
      local entry = arrangement.capturePanel(held, panels, tags, target, available)
      if entry then
        entries[#entries + 1] = entry
      else
        logging.report('a ' .. target.kind .. ' panel has no identity, so it is not saved', 'warn')
      end
    end
  end
  return { entries = entries }
end

-- Live captures replace placement and general tags. Only migration can remove the held legacy tags.
function arrangement.merge(previous: format.File, captured: format.File): format.File
  local saved = arrangement.slotsFor(previous)
  local entries: { Entry } = {}
  for index, entry in captured.entries do
    local key = arrangement.slotKey(entry.kind, entry.key, entry.slot)
    local earlier = saved[key]
    if earlier and earlier.legacyTags then
      local updated = table.clone(entry)
      updated.legacyTags = earlier.legacyTags
      entry = updated
    end
    entries[index] = entry
    saved[key] = nil
  end
  for _, entry in previous.entries do
    if saved[arrangement.slotKey(entry.kind, entry.key, entry.slot)] then
      entries[#entries + 1] = entry
    end
  end
  return { entries = entries }
end

-- Applies saved pose and size. The format refuses an entry
-- whose pose does not decode. The input lock, curve, and transform lock belong to the properties store. A window entry
-- with a density asks the client for the saved content size, and the density determines the size in metres. Any other
-- window fits the saved size in metres. A monitor mirror restores its width, so a change of the host's resolution or
-- scale between runs keeps its size in metres.
function arrangement.place(target: panelsContract.Panel, entry: Entry): ()
  target:setPose(assert(vocabulary.decodePose(entry.pose)))
  local contentWidth, contentHeight, density = entry.contentWidth, entry.contentHeight, entry.density
  local setContentSize = target.setContentSize
  if target.kind == 'window' and contentWidth and contentHeight and density and setContentSize then
    setContentSize(target, contentWidth, contentHeight, contentWidth / density)
  elseif entry.width or entry.height then
    if target.kind == 'window' then
      if target.density and entry.width and entry.height then
        -- One dimension keeps a panel at a density. Both take it off, so that the content follows the saved size.
        target:setSize(entry.width, entry.height)
      end
      target:setSize(footprint(entry, target.source))
    elseif entry.width then
      target:setSize(entry.width, nil)
    else
      target:setSize(nil, entry.height)
    end
  end
end

-- Moves an unrecognised window to the place of the slot that it now borrows, without what belongs to that slot's window.
function arrangement.lend(target: panelsContract.Panel, entry: Entry): ()
  if not entry.title then
    arrangement.place(target, entry)
    return
  end
  local provisional = table.clone(entry)
  provisional.contentWidth, provisional.contentHeight, provisional.density = nil, nil, nil
  arrangement.place(target, provisional)
end

function arrangement.apply(
  context: plugin.Context,
  tags: tagsContract.Service,
  target: panelsContract.Panel,
  entry: Entry
): ()
  arrangement.place(target, entry)
  arrangement.applyTags(context, tags, target, entry)
end

-- Restores matching live panels and returns entries without a matching panel for caller-side reporting.
function arrangement.restore(
  held: slots.Slots,
  context: plugin.Context,
  panels: panelsContract.Service,
  tags: tagsContract.Service,
  file: format.File
): ({ panelsContract.Panel }, { Entry })
  local available = arrangement.slotsFor(file)
  local restored: { panelsContract.Panel } = {}
  local matched: { [Entry]: boolean } = {}

  for _, target in ipairs(panels:all()) do
    if not target.dead then
      local key = held:key(target)
      local slot = arrangement.slotOf(held, panels, target)
      local entry = key and slot and available[arrangement.slotKey(target.kind, key, slot)]
      if entry then
        arrangement.apply(context, tags, target, entry)
        restored[#restored + 1] = target
        matched[entry] = true
      end
    end
  end

  local stale: { Entry } = {}
  for _, entry in ipairs(file.entries) do
    if not matched[entry] then
      stale[#stale + 1] = entry
    end
  end
  return restored, stale
end

-- Apply migrated general tags without restoring placement over live moves.
function arrangement.restoreTags(
  held: slots.Slots,
  context: plugin.Context,
  panels: panelsContract.Service,
  tags: tagsContract.Service,
  file: format.File
): ()
  local available = arrangement.slotsFor(file)
  for _, target in ipairs(panels:all()) do
    local id = arrangement.panelId(held, panels, target)
    if id then
      local key = if id.kind == 'window' then id.appId else id.key
      local entry = available[arrangement.slotKey(id.kind, key, id.slot)]
      if entry then
        arrangement.applyTags(context, tags, target, entry)
      end
    end
  end
end

-- Restores late monitor panels. Window panels receive saved properties through the rules source.
function arrangement.arrived(
  held: slots.Slots,
  context: plugin.Context,
  panels: panelsContract.Service,
  tags: tagsContract.Service,
  file: format.File,
  target: panelsContract.Panel
): ()
  if target.kind == 'window' then
    held:hold(target.source)
    return
  end
  local key = held:key(target)
  if not key then
    return
  end
  local slot = arrangement.slotOf(held, panels, target)
  local entry = slot and arrangement.slotsFor(file)[arrangement.slotKey('monitor', key, slot)]
  if entry then
    arrangement.apply(context, tags, target, entry)
  end
end

return arrangement
