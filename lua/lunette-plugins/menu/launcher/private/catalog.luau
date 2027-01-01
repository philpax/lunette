-- Sorts applications into the launcher's categories and works out the command that starts one.

local contract = require '@lunette-contracts/applications'

local catalog = {}

-- The category that each freedesktop main category shows as.
local CATEGORIES: { [string]: string } = {
  AudioVideo = 'Media',
  Audio = 'Media',
  Video = 'Media',
  Development = 'Development',
  Education = 'Education',
  Game = 'Games',
  Graphics = 'Graphics',
  Network = 'Internet',
  Office = 'Office',
  Science = 'Science',
  Settings = 'Settings',
  System = 'System',
  Utility = 'Utilities',
}

local TERMINAL_CATEGORY = 'TerminalEmulator'
-- What terminal emulators take before the command to run.
local TERMINAL_FLAG = '-e'

-- The category of an application's first main category, or nil for one without any, which the menu lists last.
function catalog.category(categories: { read [number]: string }): string?
  for _, category in categories do
    local shown = CATEGORIES[category]
    if shown then
      return shown
    end
  end
  return nil
end

-- The command that starts an application, or nil when it expects a terminal and there is none.
function catalog.command(
  application: contract.Application,
  applications: { read [number]: contract.Application },
  terminal: { read [number]: string }?
): { string }?
  if not application.terminal then
    return table.clone(application.argv :: { string })
  end
  local command: { string }? = nil
  if terminal then
    command = table.clone(terminal) :: { string }
  else
    for _, candidate in applications do
      if not candidate.terminal and table.find(candidate.categories :: { string }, TERMINAL_CATEGORY) then
        local found = table.clone(candidate.argv :: { string })
        table.insert(found, TERMINAL_FLAG)
        command = found
        break
      end
    end
  end
  if command then
    table.move(application.argv :: { string }, 1, #application.argv, #command + 1, command)
  end
  return command
end

local function program(argv: { read [number]: string }): string
  return string.match(argv[1] or '', '[^/]*$') or ''
end

-- The terminal emulator to open by itself: the one that the setting names, without the flag that takes a command, or the
-- first listed one. Nil when there is none.
function catalog.terminal(
  applications: { read [number]: contract.Application },
  terminal: { read [number]: string }?
): contract.Application?
  if not terminal then
    for _, candidate in applications do
      if not candidate.terminal and table.find(candidate.categories :: { string }, TERMINAL_CATEGORY) then
        return candidate
      end
    end
    return nil
  end
  local argv = table.clone(terminal :: { string })
  if #argv > 1 and string.sub(argv[#argv], 1, 1) == '-' then
    table.remove(argv)
  end
  local name = program(argv)
  for _, candidate in applications do
    if program(candidate.argv) == name then
      local found = table.clone(candidate :: any)
      found.argv = argv
      return found
    end
  end
  return { id = name, name = name, argv = argv, categories = { TERMINAL_CATEGORY }, terminal = false }
end

return catalog
