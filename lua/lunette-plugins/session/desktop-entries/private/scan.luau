-- Reads the desktop entries below the host's data directories, a few files at a time. LÖVR's filesystem reads inside
-- what is mounted, so a scan mounts one directory after another where nothing else looks, and unmounts each when done.
local applications = require '@lunette-contracts/applications'
local entry = require './entry'

local scan = {}

type Application = applications.Application

export type Scan = {
  -- Reads up to so many files or folders. Answers the applications once all are read, and nil before.
  read step: (count: number) -> { Application }?,
  -- Unmounts what the scan has mounted.
  read stop: () -> (),
}

local MOUNTPOINT = 'lunette-desktop-entries'
local SUFFIX = '.desktop'
-- A link can lead back to a folder above it.
local DEEPEST = 6

type Item = { read path: string, read id: string, read depth: number }

-- `directories` are absolute, the most important first.
function scan.new(directories: { read [number]: string }, preferences: entry.Preferences): Scan
  local index = 0
  local mounted: string? = nil
  local pending: { Item } = {}
  -- The first directory that has an entry decides, also when its entry hides the application.
  local seen: { [string]: boolean } = {}
  local found: { Application } = {}

  local function stop(): ()
    local path = mounted
    mounted = nil
    if path then
      lovr.filesystem.unmount(path)
    end
  end

  local function open(item: Item): ()
    for _, name in lovr.filesystem.getDirectoryItems(item.path) do
      table.insert(pending, {
        path = `{item.path}/{name}`,
        id = if item.id == '' then name else `{item.id}-{name}`,
        depth = item.depth + 1,
      })
    end
  end

  local function visit(item: Item): ()
    if string.sub(item.id, -#SUFFIX) == SUFFIX then
      local id = string.sub(item.id, 1, -#SUFFIX - 1)
      if seen[id] then
        return
      end
      seen[id] = true
      local text = lovr.filesystem.read(item.path)
      local application = if type(text) == 'string' then entry.parse(id, text, preferences) else nil
      if application then
        table.insert(found, application)
      end
    elseif item.depth < DEEPEST and lovr.filesystem.isDirectory(item.path) then
      open(item)
    end
  end

  return {
    step = function(count: number): { Application }?
      for _ = 1, count do
        local item = table.remove(pending)
        if item then
          visit(item)
        else
          stop()
          index += 1
          local directory = directories[index]
          if not directory then
            table.sort(found, function(first: Application, second: Application): boolean
              local a, b = string.lower(first.name), string.lower(second.name)
              return if a == b then first.id < second.id else a < b
            end)
            return found
          end
          -- A directory that is missing, or that another name has already led to, does not mount.
          local path = directory .. '/applications'
          if lovr.filesystem.mount(path, MOUNTPOINT, true) then
            mounted = path
            open { path = MOUNTPOINT, id = '', depth = 0 }
          end
        end
      end
      return nil
    end,
    stop = stop,
  }
end

return scan
