-- Withdraws each provider the backdrop depends on and checks that only its dependents leave, then recover.
local testing = require '@testing'
local expect = testing.expect
local vrUi = require '@testing/vr-ui'
local backdrop = require '../'
local checks = require './support/lifetime-checks'
local lifetimes = require './support/lifetimes'
local recorded = require './support/panels'

type Services = lifetimes.Services

local test = testing.suite()
local panelName = checks.panelName
local backdropName = checks.backdropName

test('provider outages withdraw only dependent backdrop children and recover without duplicate resources', function()
  local factory = backdrop.create()
  local recorder = recorded.recorder()
  local session = testing.boot(lifetimes.entries(factory))
  local native = session.native
  local driver = vrUi.hands(native)
  local process = native.newProcess(51)
  local source = { kind = 'process', process = process }
  factory.choice:setMode 'attention'
  factory.choice:attend(process)
  factory.choice:setResponse(0.25)
  native.events.mainSessionVisible = false
  local observed = lifetimes.observe(session)
  local function services(): Services
    local result = {}
    for name, observer in observed do
      if observer.instance:state() == 'active' then
        result[name] = observer.service
      end
    end
    return result
  end
  local pcm = checks.tone()
  checks.step(native, source, nil, pcm)
  checks.step(native, source, nil, pcm)
  session:draw()
  local backdropShaders = checks.backdropShaders(native)
  expect.truthy(#backdropShaders > 0, 'the first draw compiles backdrop shaders')
  checks.open(driver, services())
  session:draw()
  local baseline = checks.totals(native, services())
  expect.truthy(baseline.textures > 0, 'the renderer allocates textures')
  local initialParent, initialChildren = checks.children(session.runtime:snapshot())
  for _, name in { 'response', 'attention', 'controls' } do
    expect.equal(
      assert(initialChildren[backdropName .. '/' .. name], 'the ' .. name .. ' child exists').state,
      'active',
      'child is active before outages'
    )
  end
  local cases = {
    {
      provider = 'audio',
      unavailable = { response = true, ['process-status'] = true },
      readers = 0,
      status = 'audio provider unavailable',
    },
    {
      provider = 'audio-analysis',
      unavailable = { response = true },
      readers = 0,
      status = 'audio provider unavailable',
    },
    {
      provider = 'panels',
      unavailable = { attention = true },
      readers = baseline.audio,
      status = 'Attention unavailable',
    },
    {
      provider = 'surfaces',
      unavailable = { attention = true, controls = true },
      readers = baseline.audio,
    },
    { provider = 'menu', unavailable = { controls = true }, readers = baseline.audio },
    { provider = 'ui-host', unavailable = { controls = true }, readers = baseline.audio },
    { provider = 'ui-standard', unavailable = { controls = true }, readers = baseline.audio },
  }
  for _, case in cases do
    local beforeParent, beforeChildren = checks.children(session.runtime:snapshot())
    expect.equal(factory.choice.frozen, true, 'open controls freeze attention before withdrawal')
    session.instances[case.provider]:disable()
    session.runtime:drain()
    local parent, current = checks.children(session.runtime:snapshot())
    expect.equal(parent.state, 'active', case.provider .. ' outage leaves the frame-only parent active')
    expect.equal(
      parent.activationId,
      beforeParent.activationId,
      case.provider .. ' outage does not replace the renderer'
    )
    for name, previous in beforeChildren do
      local suffix = string.sub(name, #backdropName + 2)
      local child = assert(current[name], 'the dependent child remains recoverable')
      if case.unavailable[suffix] then
        expect.truthy(child.state ~= 'active', case.provider .. ' withdraws ' .. suffix)
      else
        expect.equal(child.state, 'active', case.provider .. ' leaves ' .. suffix .. ' active')
        expect.equal(child.activationId, previous.activationId, case.provider .. ' keeps ' .. suffix .. ' activation')
      end
    end
    expect.equal(
      checks.live(native.events.audio),
      case.readers,
      case.provider .. ' outage keeps only the expected native readers'
    )
    expect.equal(factory.choice.attended, process, case.provider .. ' outage retains the attended process')
    expect.equal(factory.choice.frozen, not case.unavailable.controls, 'controls cleanup releases its attention freeze')
    local currentServices = services()
    if currentServices.menu then
      local actionCount = 0
      for _, action in currentServices.menu:list() do
        if action.id == 'desktop/backdrop/open' then
          actionCount += 1
        end
      end
      expect.equal(actionCount, if case.unavailable.controls then 0 else 1, 'controls own exactly their menu action')
    end
    if currentServices.host then
      expect.equal(
        checks.registrations(currentServices.host, 'panel', panelName),
        if case.unavailable.controls then 0 else 1,
        'controls own exactly their UI panel'
      )
    end
    native.events.draw = {}
    checks.step(native)
    expect.equal(
      #factory.choice.processStatuses,
      if case.provider == 'audio' then 0 else 1,
      'raw status is independent of analysis'
    )
    expect.equal(session:draw(), false, 'the renderer draws through the provider outage')
    expect.equal(checks.live(backdropShaders, 'released'), #backdropShaders, 'the renderer keeps its shaders')
    if case.status then
      expect.truthy(checks.statusContains(recorder, case.status), 'the control panel reports the missing provider')
    end
    session.instances[case.provider]:enable()
    session.runtime:drain()
    checks.step(native, source, nil, pcm)
    local recovered = services()
    expect.equal(factory.choice.attended, process, case.provider .. ' recovery retains the attended process')
    expect.equal(factory.choice.response, 0.25, 'child reactivation retains response choices')
    if case.unavailable.controls then
      expect.equal(recorded.visible(assert(recovered.host), panelName), false, 'recovered controls start closed')
      checks.open(driver, recovered)
    end
    session:draw()
    checks.sameTotals(native, recovered, baseline, case.provider .. ' recovery')
    expect.equal(#testing.takeReports(), 0, 'provider recovery leaves no plugin failure')
  end

  local meshes = table.clone(native.events.render.meshAcquisitions)
  local shaders = table.clone(native.events.render.shaderAcquisitions)
  local textures = table.clone(native.events.render.textureAcquisitions)
  local samplers = table.clone(native.events.render.samplerAcquisitions)
  session.instances.frame:disable()
  session.runtime:drain()
  expect.truthy(session.instances[backdropName]:state() ~= 'active', 'a frame outage withdraws the renderer itself')
  expect.equal(checks.live(native.events.audio), 0, 'a frame outage releases both raw and analysis readers')
  for _, handle in meshes do
    expect.equal(handle.released, true, 'a frame outage releases mesh resources')
  end
  for _, handle in shaders do
    expect.equal(handle.released, true, 'a frame outage releases shader resources')
  end
  expect.equal(checks.liveAllocated(textures), 0, 'a frame outage releases the allocated textures')
  for _, handle in samplers do
    expect.equal(handle.released, true, 'a frame outage releases sampler resources')
  end
  session.instances.frame:enable()
  session.runtime:drain()
  checks.step(native, source, nil, pcm)
  checks.step(native, source, nil, pcm)
  checks.open(driver, services())
  session:draw()
  checks.sameTotals(native, services(), baseline, 'frame recovery')
  local parent = checks.children(session.runtime:snapshot())
  expect.truthy(parent.activationId ~= initialParent.activationId, 'frame recovery creates a fresh renderer activation')
  local frameErrors: { string } = {}
  for _, report in native.events.reported do
    frameErrors[#frameErrors + 1] = report.message .. '\n' .. report.traceback
  end
  expect.equal(#frameErrors, 0, 'outages leave no frame errors: ' .. table.concat(frameErrors, '\n'))
  session:close()
  native.assertResourcesReleased()
end)

return test
