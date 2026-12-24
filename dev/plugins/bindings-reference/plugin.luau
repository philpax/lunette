-- Writes the bindings reference from the bindings service's inspection into the save directory, then quits the
-- session. The reference run composes it last, so every other plugin has activated and registered its bindings when
-- it starts. See README.md.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local composition = require '@lunette-contracts/composition'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local reference = require './private/reference'
local readiness = require './private/readiness'

-- The directory in the save directory that `make bindings` copies to docs/users/bindings.
local DIRECTORY = 'bindings-reference'

local function ensureDirectory(path: string): ()
  if not lovr.filesystem.isDirectory(path) then
    local _, problem = lovr.filesystem.createDirectory(path)
    if not lovr.filesystem.isDirectory(path) then
      error(`bindings reference: {path} could not be created in the save directory: {tostring(problem)}`, 0)
    end
  end
end

local function write(files: { reference.File }): ()
  ensureDirectory(DIRECTORY)
  for _, file in files do
    local path = DIRECTORY .. '/' .. file.path
    local parent = string.match(path, '^(.*)/[^/]*$')
    if parent then
      ensureDirectory(parent)
    end
    local written, problem = lovr.filesystem.write(path, file.contents)
    if not written then
      error(`bindings reference: {path} could not be written to the save directory: {tostring(problem)}`, 0)
    end
  end
end

local function generate(context: plugin.Context): ()
  local compositionService = context:require(composition.capability)
  local problems = readiness.problems(compositionService:snapshot(), compositionService:ownerId(context))
  if #problems > 0 then
    error(
      'bindings reference: the reference lists only plugins that activate, and these did not: '
        .. table.concat(problems, '; '),
      0
    )
  end
  write(reference.files(context:require(bindings.capability):list()))
end

return plugin.consumer<<{}, {}>> {
  name = 'dev/bindings-reference',
  requires = { bindings.capability, composition.capability },
  init = function(context: plugin.Context, _settings: {}): ()
    -- Nothing else ends the run, so a failure is reported and becomes its exit status rather than leaving it running.
    local generated, failure = pcall(generate, context)
    if not generated then
      logging.report(tostring(failure), 'error')
    end
    lovr.event.quit(if generated then 0 else 1)
  end,
}
