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
  local width, height = footprint(entry, window)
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

function arrangement.capturePanel(
  held: slots.Slots,
  panels: panelsContract.Service,
  tags: tagsContract.Service,
  target: panelsContract.Panel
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
  -- A panel set to a density by resize or restore keeps its content size. Other panels keep their size in metres.
  local density = target.density
  local atDensity = density ~= nil and target.contentWidth ~= nil and target.contentHeight ~= nil
  return {
    kind = target.kind,
    key = key,
    slot = slot,
    pose = vocabulary.encodePose(target.pose),
    width = target.width,
    height = target.height,
    contentWidth = if atDensity then target.contentWidth else nil,
    contentHeight = if atDensity then target.contentHeight else nil,
    density = if atDensity then density else nil,
    tags = names,
  }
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

local function applyTags(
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

function arrangement.capture(held: slots.Slots, panels: panelsContract.Service, tags: tagsContract.Service): format.File
  local entries: { Entry } = {}
  for _, target in ipairs(panels:all()) do
    if not target.dead then
      local entry = arrangement.capturePanel(held, panels, tags, target)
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

-- Applies saved pose, size, and tag membership. Tag holds belong to the binding context. The format refuses an entry
-- whose pose does not decode. The input lock, curve, and transform lock belong to the properties store. A window entry
-- with a density asks the client for the saved content size, and the density determines the size in metres. Any other
-- window fits the saved size in metres. A monitor mirror restores its width, so a change of the host's resolution or
-- scale between runs keeps its size in metres.
function arrangement.apply(
  context: plugin.Context,
  tags: tagsContract.Service,
  target: panelsContract.Panel,
  entry: Entry
): ()
  target:setPose(assert(vocabulary.decodePose(entry.pose)))
  local contentWidth, contentHeight, density = entry.contentWidth, entry.contentHeight, entry.density
  local setContentSize = target.setContentSize
  if target.kind == 'window' and contentWidth and contentHeight and density and setContentSize then
    setContentSize(target, contentWidth, contentHeight, contentWidth / density)
  elseif entry.width or entry.height then
    if target.kind == 'window' then
      target:setSize(footprint(entry, target.source))
    elseif entry.width then
      target:setSize(entry.width, nil)
    else
      target:setSize(nil, entry.height)
    end
  end
  applyTags(context, tags, target, entry)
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
        applyTags(context, tags, target, entry)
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
