local testing = require '@testing'
local expect = testing.expect
local rulesContract = require '@lunette-contracts/rules'

local test = testing.suite()

type Window = { id: number, dead: boolean, width: number, height: number, appId: string, title: string }
type Context = testing.Context

local function start(): (testing.Session, rulesContract.Service, Context, Window)
  local session = testing.start { 'rules' }
  local observed = session:observe(rulesContract.capability)
  local window = { id = 1, dead = false, width = 800, height = 600, appId = 'fixture', title = 'Fixture' }
  return session, observed.service, observed.context, window
end

-- Counts a rules service's sources from its inspection.
local function sourceCount(rules: rulesContract.Service): number
  local count = 0
  for _, entry in rules:inspect().registrations do
    if entry.kind == 'ruleSource' then
      count += 1
    end
  end
  return count
end

test('a rule matches by value or predicate, and where over the whole window', function()
  local session, rules, owner, window = start()
  rules:setRules(owner, {
    name = 'matching',
    precedence = 100,
    rules = {
      {
        match = {
          appId = function(value: string): boolean
            return value == 'fixture'
          end,
          title = 'Fixture',
        },
        properties = { width = 1 },
      },
      {
        match = {
          appId = 'fixture',
          where = function(): boolean
            return false
          end,
        },
        properties = { chrome = true },
      },
    },
  })
  local resolved = rules:resolve(window)
  expect.equal(resolved.width, 1, 'a predicate and a literal')
  expect.equal(resolved.chrome, nil, 'where refusing overrides a matching field')
  expect.raises(function()
    rules:setRules(owner, { rules = { { match = { typo = true } } } })
  end, 'unsupported match field typo', 'an unsupported match key')
  session:close()
end)

test('a higher precedence source wins a key, and only the winning evaluator is called', function()
  local session, rules, owner, window = start()
  local literal = function() end
  rules:addSource(owner, {
    name = 'low',
    precedence = 10,
    resolve = function(): { read width: () -> never, read chrome: boolean, read callback: () -> () }
      return {
        width = function(): never
          error 'overwritten evaluator called'
        end,
        chrome = false,
        callback = literal,
      }
    end,
  })
  rules:addSource(owner, {
    name = 'high',
    precedence = 20,
    resolve = function(): { read width: (Window) -> number }
      return {
        width = function(source: Window): number
          return source.width / 400
        end,
      }
    end,
  })
  local resolved = rules:resolve(window)
  expect.equal(resolved.width, 2, 'the winning evaluator')
  expect.equal(resolved.chrome, false, 'a key no higher source sets')
  expect.equal(resolved.callback, literal, 'a function under an unnamed key is a literal')
  session:close()
end)

test('a source name is registered once, and a disposed name is free again', function()
  local session, rules, owner = start()
  local source = {
    name = 'same',
    precedence = 100,
    resolve = function(): nil
      return nil
    end,
  }
  local first = rules:addSource(owner, source)
  expect.raises(function()
    rules:addSource(owner, source)
  end, nil, 'a duplicate source name')
  first:dispose()
  rules:addSource(owner, source)
  expect.equal(sourceCount(rules), 1, 'the sources after the replacement')
  session:close()
end)

test('lock properties evaluate booleans and reject malformed literals and evaluator results', function()
  local session, rules, owner, window = start()
  for _, value in { true, false } do
    local source = rules:addSource(owner, {
      name = 'locks',
      precedence = 100,
      resolve = function(): rulesContract.Properties
        return {
          locked = function(): boolean
            return value
          end,
        }
      end,
    })
    expect.equal(rules:resolve(window).locked, value, 'the lock evaluator returns its boolean')
    source:dispose()
  end
  expect.raises(function()
    rules:setRules(owner, { rules = { { properties = { locked = 'yes' } } } })
  end, 'property locked', 'a nonboolean lock literal is refused')
  rules:addSource(owner, {
    name = 'bad-lock',
    precedence = 100,
    resolve = function(): any
      return {
        locked = function(): string
          return 'yes'
        end,
      }
    end,
  })
  expect.raises(function()
    rules:resolve(window)
  end, 'property locked', 'a nonboolean lock result is refused')
  session:close()
end)

test('a content size is given whole and positive, by a rule or a source, and checked when evaluated', function()
  local session, rules, owner, window = start()
  expect.raises(function()
    rules:setRules(owner, { rules = { { properties = { contentWidth = 1200 } } } })
  end, 'contentWidth and contentHeight together', 'a width without a height')
  expect.raises(function()
    rules:setRules(owner, { rules = { { properties = { contentWidth = 1200, contentHeight = -1 } } } })
  end, 'positive numbers', 'a negative height')
  local answered: { [string]: unknown } = { contentHeight = 800 }
  rules:addSource(owner, {
    name = 'partial',
    precedence = 50,
    resolve = function(): any
      return answered
    end,
  })
  expect.raises(function()
    rules:resolve(window)
  end, 'contentWidth and contentHeight together', 'a source that answers half a content size')
  answered = {
    contentWidth = function(): number?
      return nil
    end,
    contentHeight = 800,
  }
  expect.raises(function()
    rules:resolve(window)
  end, 'evaluated rule properties', 'a function that answers nothing for one dimension')
  answered = { contentWidth = 1200, contentHeight = 800 }
  local resolved = rules:resolve(window)
  expect.equal(resolved.contentWidth, 1200, 'a whole content size resolves')
  session:close()
end)

return test
