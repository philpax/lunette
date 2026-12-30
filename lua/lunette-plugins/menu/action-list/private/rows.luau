-- Turns callback-free menu snapshots into the rows that the menu shows: a heading for each group, in the menu contract's
-- order and then alphabetically, followed by the group's actions by their order and then their labels. The top group has
-- no heading, and actions without a group come last, under Other. A submenu's groups are in alphabetical order.
local uiHost = require '@lunette-contracts/ui-host'
local menu = require '@lunette-contracts/menu'

local rows = {}

export type Snapshot = { read [number]: menu.Descriptor }

export type Row =
  {
    read kind: 'action',
    -- The row's node key, which encodes the action id so that ids may contain separators.
    read key: string,
    read descriptor: menu.Descriptor,
    read title: string,
    read trailing: string?,
  }
  | { read kind: 'group', read key: string, read title: string }

-- A row of an action's submenu.
export type ItemRow =
  { read kind: 'item', read key: string, read item: menu.ItemDescriptor, read title: string }
  | { read kind: 'group', read key: string, read title: string }

-- What grouping reads of an action or an item.
type Named = { read id: string, read label: string, read group: string, read order: number? }

type Group = { name: string, title: string, members: { any } }

local UNGROUPED = 'Other'

local before: (string, string) -> boolean

-- The entries by group, groups and their members in order. `first` names the groups that precede the others.
local function grouped(entries: { read [number]: Named }, first: { read [number]: string }): { Group }
  local ranks: { [string]: number } = {}
  for index, name in first do
    ranks[name] = index
  end
  local byName: { [string]: Group } = {}
  local result: { Group } = {}
  for _, entry in entries do
    local name = entry.group
    local group = byName[name]
    if not group then
      group = { name = name, title = if name == '' then UNGROUPED else name, members = {} }
      byName[name] = group
      table.insert(result, group)
    end
    table.insert(group.members, entry)
  end
  table.sort(result, function(a: Group, b: Group): boolean
    if (a.name == '') ~= (b.name == '') then
      return b.name == ''
    end
    local rankA, rankB = ranks[a.name] or math.huge, ranks[b.name] or math.huge
    return if rankA ~= rankB then rankA < rankB else before(a.name, b.name)
  end)
  for _, group in result do
    table.sort(group.members, function(a: Named, b: Named): boolean
      local orderA, orderB = a.order or math.huge, b.order or math.huge
      if orderA ~= orderB then
        return orderA < orderB
      elseif a.label ~= b.label then
        return before(a.label, b.label)
      end
      return a.id < b.id
    end)
  end
  return result
end

function rows.rows(snapshot: Snapshot): { Row }
  local result: { Row } = {}
  for _, group in grouped(snapshot, menu.GROUPS) do
    if group.name ~= menu.TOP then
      local heading: Row = { kind = 'group', key = rows.groupKey(group.name), title = group.title }
      table.insert(result, heading)
    end
    for _, member in group.members do
      local descriptor = member :: menu.Descriptor
      local action: Row = {
        kind = 'action',
        key = rows.key(descriptor.id),
        descriptor = descriptor,
        title = descriptor.label,
        trailing = if not descriptor.enabled then 'Unavailable' elseif descriptor.submenu then '›' else nil,
      }
      table.insert(result, action)
    end
  end
  return result
end

function rows.items(items: { read [number]: menu.ItemDescriptor }): { ItemRow }
  local result: { ItemRow } = {}
  for _, group in grouped(items, {}) do
    local heading: ItemRow = { kind = 'group', key = rows.groupKey(group.name), title = group.title }
    table.insert(result, heading)
    for _, member in group.members do
      local item = member :: menu.ItemDescriptor
      local row: ItemRow = { kind = 'item', key = rows.key(item.id), item = item, title = item.label }
      table.insert(result, row)
    end
  end
  return result
end

-- How well a title answers what the user typed: 1 when it starts with it, 2 when one of its words does, 3 when it holds
-- every word that was typed, and nil otherwise.
local function matches(title: string, query: string): number?
  local text = string.lower(title)
  if string.sub(text, 1, #query) == query then
    return 1
  elseif string.find(text, ' ' .. query, 1, true) then
    return 2
  end
  for word in string.gmatch(query, '%S+') do
    if not string.find(text, word, 1, true) then
      return nil
    end
  end
  return 3
end

-- The items whose titles answer what the user typed, best first and without headings, or every row for an empty query.
function rows.matching(items: { ItemRow }, typed: string): { ItemRow }
  local query = string.lower(string.match(typed, '^%s*(.-)%s*$') or '')
  if query == '' then
    return items
  end
  type Match = { row: ItemRow, rank: number }
  local found: { Match } = {}
  for _, row in items do
    local rank = if row.kind == 'item' then matches(row.title, query) else nil
    if rank then
      table.insert(found, { row = row, rank = rank })
    end
  end
  table.sort(found, function(a: Match, b: Match): boolean
    if a.rank ~= b.rank then
      return a.rank < b.rank
    elseif a.row.title ~= b.row.title then
      return before(a.row.title, b.row.title)
    end
    return a.row.key < b.row.key
  end)
  local result: { ItemRow } = {}
  for index, match in found do
    result[index] = match.row
  end
  return result
end

-- The key of an action's row.
function rows.key(id: string): string
  return uiHost.keyOf(id)
end

-- The key of a group's heading. An encoded action id never begins with %00, because the encoding escapes only
-- printable separators, so a heading cannot share a key with an action.
function rows.groupKey(group: string): string
  return '%00' .. uiHost.keyOf(group)
end

-- Alphabetical order that ignores case and reads runs of digits as numbers, so Workspace 2 comes before Workspace 10.
-- The exact text breaks ties.
before = function(first: string, second: string): boolean
  local a, b = string.lower(first), string.lower(second)
  local i, j = 1, 1
  while i <= #a and j <= #b do
    local digitsA = string.match(a, '^%d+', i)
    local digitsB = string.match(b, '^%d+', j)
    if digitsA and digitsB then
      local numberA, numberB = tonumber(digitsA) :: number, tonumber(digitsB) :: number
      if numberA ~= numberB then
        return numberA < numberB
      end
      i += #digitsA
      j += #digitsB
    else
      local charA, charB = string.sub(a, i, i), string.sub(b, j, j)
      if charA ~= charB then
        return charA < charB
      end
      i += 1
      j += 1
    end
  end
  if (#a - i) ~= (#b - j) then
    return #a - i < #b - j
  end
  return first < second
end

return rows
