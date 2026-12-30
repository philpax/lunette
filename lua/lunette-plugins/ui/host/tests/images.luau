local testing = require '@testing'
local images = require '../private/rendering/images'
local expect = testing.expect
local test = testing.suite()

local function document(color: string): any
  return {
    kind = 'svg',
    data = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="{color}"/></svg>`,
  }
end

test('an image is made once for each document and size class, and released once nothing draws it', function()
  local session = testing.boot {}
  local recorder = session.native.events.render
  local cache = images.new()
  local red, blue = document 'red', document 'blue'
  local small, large = images.class(0.011, 0.011), images.class(0.05, 0.011)
  expect.equal(images.class(0.0115, 0.011), small, 'a small change of size keeps the class')
  expect.truthy(small ~= large and large ~= images.class(0.011, 0.05), 'width and height count apart')
  local first = images.texture(cache, red, small)
  expect.equal(images.texture(cache, document 'red', small), first, 'the same document draws the same texture')
  expect.truthy(images.texture(cache, red, large) ~= first, 'another size has its own')
  expect.truthy(images.texture(cache, blue, small) ~= first, 'and so has another document')
  expect.equal(#recorder.textureAcquisitions, 3)
  for _ = 1, 301 do
    images.collect(cache)
    images.texture(cache, red, small)
  end
  expect.equal(images.texture(cache, red, small), first, 'an image in use stays')
  local live = 0
  for _, texture in recorder.textureAcquisitions :: any do
    live += if texture.released then 0 else 1
  end
  expect.equal(live, 1, 'the others are gone')
  images.release(cache)
  expect.equal(next(cache.documents), nil, 'nothing is held')
  session:close()
  recorder:assertResourcesReleased()
end)

return test
