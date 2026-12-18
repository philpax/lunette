-- Exercises backdrop lifetimes through real providers, source reloads, and public VR controls.
local testing = require '@testing'
local expect = testing.expect
local lunette = require '@lunette'
local vrUi = require '@testing/vr-ui'
local checks = require './support/lifetime-checks'
local recorded = require './support/panels'
local render = require '@testing/render'

local test = testing.suite()
local panelName = checks.panelName
local backdropName = checks.backdropName
local system = { kind = 'system' }

local function shaderGenerationReleased(
  native: testing.Native,
  meshes: { render.Mesh },
  shaders: { render.Shader },
  textures: { render.Texture },
  samplers: { render.Sampler }
): ()
  for _, handle in meshes do
    expect.equal(handle.released, true, 'the previous backdrop mesh is released')
  end
  for _, handle in shaders do
    expect.equal(handle.released, true, 'the previous backdrop shader is released')
  end
  for _, handle in textures do
    expect.equal(handle.released, true, 'the previous texture is released')
  end
  for _, handle in samplers do
    expect.equal(handle.released, true, 'the previous sampler is released')
  end
  expect.equal(
    native.events.audioOpened - native.events.audioClosed,
    checks.live(native.events.audio),
    'native reader accounting'
  )
  expect.equal(native.events.audioStreamsOpened - native.events.audioStreamsClosed, 1, 'one source stream remains')
end

-- Source reload starts a new contract epoch, so no later case uses the previous module fixtures.
local function sourceReloads()
  local ok, failure = pcall(function()
    local native = testing.native()
    native.events.mainSessionVisible = false
    local process = native.newProcess(41, { 'fixture-player' })
    local pcm = checks.tone()
    testing.host.useConfiguration 'lua/lunette-plugins/environment/backdrop/tests/support/source-reload'
    require 'main'
    lovr.load()
    local fixture = vrUi.hands(native)
    local baseline
    local subscriptions = {}
    for name in native.events.subscriptions do
      subscriptions[name] = native.subscriptionCount(name)
    end
    -- The second reload shows that a released generation stays released and that the next one starts clean.
    for reload = 1, 2 do
      local services = assert(_G.backdropReloadServices, 'the reload configuration exposes live public services')
      checks.step(native, system, nil, pcm)
      checks.step(native, system, nil, pcm)
      expect.equal(lovr.draw(native.events.pass), false, 'the backdrop draws without vetoing submission')
      expect.truthy(native.events.audioCopies > 0, 'synthetic PCM reaches real audio analysis')
      checks.open(fixture, services)
      checks.defaults(services)
      lovr.draw(native.events.pass)
      baseline = baseline or checks.totals(native, services)
      expect.truthy(baseline.textures > 0, 'the renderer allocates textures')
      checks.sameTotals(native, services, baseline, 'source generation ' .. reload)
      local beforeParent, beforeChildren = checks.children(services.composition:snapshot())
      expect.equal(beforeParent.state, 'active', 'the renderer is active')
      for _, name in { 'response', 'attention', 'controls' } do
        expect.equal(
          assert(beforeChildren[backdropName .. '/' .. name], 'the ' .. name .. ' child exists').state,
          'active',
          'the child is active'
        )
      end
      local recorder = assert(services.recorder)
      checks.click(fixture, recorder, 'body/applications/content/scroll/rows/application-1')
      recorded.slide(fixture, recorder, panelName, 'body/intensity/content/response', 0.25)
      checks.step(native, { kind = 'process', process = process }, nil, pcm)
      fixture:step(0)
      expect.equal(checks.shown(recorder).mode, 'application', 'the VR list pins an application')
      expect.equal(checks.shown(recorder).pinned, 'application-1', 'the live process handle is selected')
      expect.equal(checks.shown(recorder).response, 0.25, 'the response slider snaps to the Low detent')

      services.composition:disable(backdropName)
      expect.equal(checks.live(native.events.audio), 0, 'plugin disable closes native-owned readers')
      expect.equal(checks.registrations(services.host, 'panel', panelName), 0, 'plugin disable removes controls')
      services.composition:enable(backdropName)
      checks.step(native, { kind = 'process', process = process }, nil, pcm)
      checks.open(fixture, services)
      local reactivated = checks.shown(recorder)
      expect.equal(reactivated.mode, 'application', 'reactivation retains the factory mode')
      expect.equal(reactivated.pinned, 'application-1', 'reactivation retains the factory process')
      expect.equal(reactivated.response, 0.25, 'reactivation retains response')
      expect.equal(reactivated.motion, 1, 'reactivation retains motion')
      checks.click(fixture, recorder, 'body/enabled')
      checks.click(fixture, recorder, 'body/reactive')
      fixture:step(0)
      expect.equal(checks.shown(recorder).enabled, false, 'the VR toggle disables the backdrop')
      expect.equal(checks.shown(recorder).reactive, false, 'the VR toggle disables audio reactivity')
      local oldHost = assert(services.host)
      local meshes = table.clone(native.events.render.meshAcquisitions)
      local shaders = table.clone(native.events.render.shaderAcquisitions)
      local textures = table.clone(native.events.render.textureAcquisitions)
      local samplers = table.clone(native.events.render.samplerAcquisitions)
      local loaded, failure = lunette.reload()
      expect.truthy(loaded, tostring(failure))
      expect.falsy(
        pcall(function()
          oldHost:inspect()
        end),
        'source reload withdraws the previous UI host service'
      )
      local current = assert(_G.backdropReloadServices, 'the next source generation loads')
      checks.step(native, system, nil, pcm)
      checks.step(native, system, nil, pcm)
      expect.equal(lovr.draw(native.events.pass), false, 'the next generation renders')
      shaderGenerationReleased(native, meshes, shaders, textures, samplers)
      checks.open(fixture, current)
      checks.defaults(current)
      lovr.draw(native.events.pass)
      checks.sameTotals(native, current, baseline, 'reload ' .. reload)
      expect.equal(#testing.takeReports(), 0, 'reload leaves no plugin failure report')
      expect.equal(#native.events.reported, 0, 'reload leaves no frame failure report')
      for name in native.events.subscriptions do
        expect.equal(
          native.subscriptionCount(name),
          subscriptions[name] or 0,
          'reload preserves the native subscription count for ' .. name
        )
      end
      checks.open(fixture, current)
    end
    expect.equal(lovr.quit(), false, 'quit does not veto')
    expect.equal(#testing.host.shutdown(), 0, 'source-reloaded runtimes shut down cleanly')
    native.assertResourcesReleased()
  end)
  if not ok then
    if lovr.quit then
      lovr.quit()
    end
    testing.host.shutdown()
    error(failure, 0)
  end
end

test('source reloads release backdrop generations and reset only source-reloaded choices', sourceReloads)

return test
