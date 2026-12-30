local schema = require '@lunette-plugin/schema'

local descriptor = schema.object {
  -- The command that runs an application which expects a terminal, to which the application's own command is appended,
  -- such as `{ 'foot', '-e' }`. Without it the launcher takes the first application in the TerminalEmulator category and
  -- appends `-e`.
  terminal = schema.optional(schema.array(schema.string { minLength = 1 }, { minLength = 1 })),
}

export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
