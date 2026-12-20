-- Starts the history provider with a producer whose subjects hold one number each. Each subject's mode chooses what
-- the producer's handler answers for it, so a case can refuse, raise, or close one subject.
local testing = require '@testing'
local schema = require '@lunette-plugin/schema'
local history = require '@lunette-contracts/history'
local historyPlugin = require '@lunette-plugins/session/history'

local fixture = {}

local VALUES = schema.object { value = schema.number() }
export type Values = schema.Output<typeof(VALUES)>

fixture.KIND = history.kind<<Values>> { name = 'test/counter', version = 1, schema = VALUES }

export type Mode = 'ready' | 'refuse' | 'closed' | 'raise-check' | 'raise-apply'

export type Fixture = {
  session: testing.Session,
  native: testing.Native,
  service: history.Service,
  owner: testing.Context,
  observed: testing.Observed<history.Service>,
  values: { [string]: number },
  modes: { [string]: Mode },
  -- Every handler call, as `check subject`, `apply subject value`, or `settle`.
  calls: { string },
  -- Records made by the handler's apply, which the service suppresses.
  nested: { history.Recorded },
  recordDuringApply: boolean,
}

export type Options = {
  read config: { read capacity: number?, read coalescingInterval: number? }?,
  -- Entries started before the history, such as bindings or menu.
  read before: { testing.ComposeEntry | string }?,
  -- Binds LÖVR's callbacks, so key presses reach the frame provider.
  read boot: boolean?,
}

function fixture.entry(config: { read capacity: number?, read coalescingInterval: number? }?): testing.ComposeEntry
  return { id = 'history', definition = historyPlugin.definition, config = config }
end

function fixture.start(options: Options?): Fixture
  local native = testing.native()
  local entries: { any } = table.clone(options and options.before or {})
  table.insert(entries, fixture.entry(options and options.config))
  local session = if options and options.boot
    then testing.boot(entries, { native = native })
    else testing.start(entries)
  local observed = session:observe(history.capability)
  local f: Fixture = {
    session = session,
    native = native,
    service = assert(observed.service),
    owner = assert(observed.context),
    observed = observed,
    values = {},
    modes = {},
    calls = {},
    nested = {},
    recordDuringApply = false,
  }
  return f
end

-- Takes the observer's service and owner again, as after a restart of the history plugin.
function fixture.refresh(f: Fixture): ()
  f.service = assert(f.observed.service, 'the observer is connected')
  f.owner = assert(f.observed.context)
end

-- Registers the producer's handler under its owner, through the service the owner required. The handler settles only
-- when given a settle, which runs after the handler logs it.
function fixture.handle(
  f: Fixture,
  owner: testing.Context?,
  service: history.Service?,
  settle: (() -> ())?
): testing.Effect
  local function check(application: history.Application<Values>): history.Readiness
    local subject = application.subject
    table.insert(f.calls, 'check ' .. subject)
    local mode = f.modes[subject] or 'ready'
    if mode == 'refuse' then
      return history.refused(subject .. ' is busy')
    elseif mode == 'closed' then
      return history.CLOSED
    elseif mode == 'raise-check' then
      error(subject .. ' check failed', 0)
    elseif f.values[subject] ~= application.from.value then
      return history.refused(subject .. ' changed since')
    end
    return history.READY
  end
  local function apply(application: history.Application<Values>): ()
    local subject = application.subject
    table.insert(f.calls, 'apply ' .. subject .. ' ' .. application.to.value)
    if f.modes[subject] == 'raise-apply' then
      error(subject .. ' apply failed', 0)
    end
    f.values[subject] = application.to.value
    if f.recordDuringApply then
      table.insert(f.nested, fixture.set(f, subject, application.to.value))
    end
  end
  local settling: (() -> ())? = nil
  if settle then
    settling = function(): ()
      table.insert(f.calls, 'settle')
      settle()
    end
  end
  return (service or f.service):handle(
    owner or f.owner,
    fixture.KIND,
    { check = check, apply = apply, settle = settling }
  )
end

function fixture.change(f: Fixture, subject: string, value: number): history.Change
  local before = f.values[subject] or 0
  f.values[subject] = value
  return history.change(fixture.KIND, { subject = subject, before = { value = before }, after = { value = value } })
end

-- Sets a subject's value and records the change.
function fixture.set(f: Fixture, subject: string, value: number, coalesce: string?): history.Recorded
  local change = fixture.change(f, subject, value)
  return f.service:record(f.owner, { label = 'set ' .. subject, changes = { change }, coalesce = coalesce })
end

-- Takes the messages of the errors reported since the last call.
function fixture.reports(f: Fixture): { string }
  local messages: { string } = {}
  for _, report in f.native.events.reported do
    table.insert(messages, report.message)
  end
  table.clear(f.native.events.reported)
  return messages
end

function fixture.labels(f: Fixture): string
  local view = f.service:view()
  local names: { string } = {}
  for _, entry in view.entries do
    table.insert(names, entry.label)
  end
  return table.concat(names, ', ') .. ' @' .. view.position
end

return fixture
