-- The applications that a user can start. A provider decides where they come from, and a launcher shows them.
local plugin = require '@lunette-plugin'

local applications = {}

export type Application = {
  read id: string,
  -- The name in the user's language.
  read name: string,
  -- The program and its arguments, as `lunette.spawn` takes them.
  read argv: { read [number]: string },
  -- The categories of the freedesktop menu specification.
  read categories: { read [number]: string },
  -- Whether the application expects to run inside a terminal emulator.
  read terminal: boolean,
  -- The working directory, or nil when the application names none.
  read directory: string?,
}

-- Runs after the list changes.
export type Listener = { read run: () -> () }

export type Service = {
  -- The applications known now, sorted by name. The list is empty until the provider has first looked.
  read list: (Service) -> { read [number]: Application },
  -- Asks the provider to look again. It never waits, and a provider that looked a moment ago ignores it.
  read refresh: (Service) -> (),
  read onChanged: (Service, plugin.Owner, Listener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>

applications.capability = plugin.capability<<Service>> { name = 'lunette/applications', version = 1 }

return applications
