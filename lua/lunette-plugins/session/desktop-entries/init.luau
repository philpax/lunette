-- Lists the applications that the host's freedesktop desktop entries describe. See README.md.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local applications = require '@lunette-contracts/applications'
local frame = require '@lunette-contracts/frame'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local listeners = require '@lunette-plugins/registration/listeners'
local environment = require '@self/private/environment'
local scan = require '@self/private/scan'

type Application = applications.Application

-- Files read in one update, so a scan spreads over frames.
local FILES = 6
-- Seconds after a scan for which its list is fresh.
local FRESH = 5

local function same(first: { read [number]: Application }, second: { read [number]: Application }): boolean
  if #first ~= #second then
    return false
  end
  for index, application in first do
    local other = second[index]
    if
      application.id ~= other.id
      or application.name ~= other.name
      or application.terminal ~= other.terminal
      or application.directory ~= other.directory
      or table.concat(application.argv :: { string }, '\0') ~= table.concat(other.argv :: { string }, '\0')
      or table.concat(application.categories :: { string }, ';') ~= table.concat(other.categories :: { string }, ';')
    then
      return false
    end
  end
  return true
end

local function init(context: plugin.Context, _settings: {}): applications.Service
  local frames: frame.Service = context:require(frame.capability)
  local observers = listeners.new<<applications.Listener>>(context)
  local known: { read [number]: Application } = {}
  local host: environment.Environment? = nil
  local running: scan.Scan? = nil
  local age = 0

  local function start(): ()
    local current = host
    if current and not running then
      running = scan.new(current.directories, current.preferences)
    end
  end

  local output = ''
  local shell = lunette.spawn { argv = environment.COMMAND }
  context:on {
    event = lunette.onProcessOutput,
    run = function(event: lunette.ProcessOutputEvent): ()
      if host or event.process.id ~= shell.id or event.stream ~= 'stdout' then
        return
      end
      output ..= event.text
      host = environment.read(output)
      start()
    end,
  }
  context:on {
    event = lunette.onProcessExited,
    run = function(event: lunette.ProcessExitedEvent): ()
      if event.process.id == shell.id and event.outcome == 'spawnFailed' then
        logging.report('no application is listed, because no shell could name the data directories', 'warn')
      end
    end,
  }

  frames:onUpdate(context, {
    phase = 'input',
    run = function(dt: number): ()
      age += dt
      local current = running
      local found = if current then current.step(FILES) else nil
      if not found then
        return
      end
      running, age = nil, 0
      if not same(known, found) then
        known = found
        observers:each('applications: changed', function(listener: applications.Listener): ()
          listener.run()
        end)
      end
    end,
  })

  context:effect(function(): () -> ()
    return function(): ()
      local current = running
      running = nil
      if current then
        current.stop()
      end
    end
  end)

  return {
    list = function(_self: applications.Service): { read [number]: Application }
      return known
    end,
    refresh = function(_self: applications.Service): ()
      if age >= FRESH then
        start()
      end
    end,
    onChanged = function(
      _self: applications.Service,
      owner: plugin.Owner,
      listener: applications.Listener
    ): plugin.Effect
      return observers:add(owner, listener)
    end,
  }
end

return plugin.provider<<{}, {}, applications.Service>> {
  name = 'applications',
  capability = applications.capability,
  requires = { frame.capability },
  build = init,
}
