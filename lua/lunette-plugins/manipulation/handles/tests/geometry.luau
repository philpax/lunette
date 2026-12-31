-- Covers the frame geometry: the regions around a panel, the space left for a hanging titlebar, the scale handle of a
-- panel that does not resize, and the content size or width that a drag gives. Native vectors hold single-precision
-- components, so points and sizes compare within a single-precision tolerance.
local testing = require '@testing'
local curved = require '@lunette-plugins/graphics/curved-surface'
local geometry = require '../private/geometry'
local expect = testing.expect
local test = testing.suite()

local function shape(overrides: { [string]: unknown }?): geometry.Shape
  local base: { [string]: unknown } =
    { width = 1, height = 0.5, curve = 0, axis = 0, below = 0, band = 0.02, resizable = true }
  for key, value in overrides or {} do
    base[key] = value
  end
  return base :: any
end

test('the frame divides into edges and corners around the panel and leaves the panel alone', function()
  local frame = shape()
  expect.equal(geometry.region(frame, 0.5, 0.25), nil, 'inside the panel')
  expect.equal(geometry.region(frame, -0.01, 0.25), 'left')
  expect.equal(geometry.region(frame, 1.01, 0.25), 'right')
  expect.equal(geometry.region(frame, 0.5, -0.01), 'top')
  expect.equal(geometry.region(frame, 0.5, 0.51), 'bottom')
  expect.equal(geometry.region(frame, -0.01, -0.01), 'top-left')
  expect.equal(geometry.region(frame, 1.01, -0.01), 'top-right')
  expect.equal(geometry.region(frame, -0.01, 0.51), 'bottom-left')
  expect.equal(geometry.region(frame, 1.002, 0.502), 'bottom-right', 'between the panel and the scale handle')
  expect.equal(geometry.region(frame, -0.03, 0.25), nil, 'beyond the frame')
end)

test('a hanging titlebar moves the bottom edge below it and keeps its own area', function()
  local frame = shape { below = 0.2 }
  expect.equal(geometry.region(frame, 0.5, 0.52), nil, 'the titlebar is not a handle')
  expect.equal(geometry.region(frame, 0.5, 0.71), 'bottom', 'the bottom edge lies below the titlebar')
  expect.equal(geometry.region(frame, -0.01, 0.6), 'left', 'the side edges run past the panel to the titlebar')
end)

test('a corner reaches along its edges, so the scale handle leaves room to resize from it', function()
  local frame = shape()
  expect.equal(geometry.region(frame, 1.01, 0.46), 'bottom-right', 'up the right edge')
  expect.equal(geometry.region(frame, 0.96, 0.51), 'bottom-right', 'and along the bottom edge')
  expect.equal(geometry.region(frame, 1.01, 0.42), 'right', 'as far as three thicknesses')
  expect.equal(geometry.region(frame, 0.05, -0.01), 'top-left', 'and so do the others')
  local small = shape { width = 0.08, height = 0.08 }
  expect.equal(geometry.region(small, -0.01, 0.04), 'left', 'a small panel keeps its edges')
  expect.equal(geometry.region(small, 0.04, -0.01), 'top')
end)

test('the scale handle lies beyond the bottom-right corner, and is all that a fixed panel can drag', function()
  local frame = shape { resizable = false }
  local u, v, radius = geometry.scaleHandle(frame)
  local outline = 2 * geometry.LINE * frame.band
  expect.near(u - radius, 1 + outline, 1e-6, 'right against the outline')
  expect.near(v - radius, 0.5 + outline, 1e-6, 'and below it')
  expect.equal(geometry.region(frame, u, v), 'scale')
  expect.equal(geometry.region(frame, u + radius * 0.9, v), 'scale', 'within its radius')
  expect.equal(geometry.region(frame, 1.01, 0.25), nil, 'a panel that does not resize has no edges')
  expect.equal(#geometry.outline(shape(), 4), 4, 'a resizable panel draws its four edges')
end)

test('the outline lies against the edge of the panel, with no gap and without covering it', function()
  local frame = shape()
  local radius = frame.band * geometry.LINE
  local top, right, bottom, left = unpack(geometry.outline(frame, 4))
  expect.near(top[1].y, -radius, 1e-6, 'above the top edge by its own radius')
  expect.near(right[1].x, 1 + radius, 1e-6, 'right of the right edge')
  expect.near(bottom[1].y, 0.5 + radius, 1e-6, 'below the bottom edge')
  expect.near(left[1].x, -radius, 1e-6, 'left of the left edge')
end)

test('a drag changes the content by its travel, and a corner changes both dimensions', function()
  local content = { width = 800, height = 600 }
  local from = vector.create(1.01, 0.25, 0)
  local width, height = geometry.resize('right', from, from + vector.create(0.05, 0.3, 0), content, 1000)
  expect.near(width, 850, 1e-4, 'the right edge widens by its travel')
  expect.equal(height, 600, 'an edge leaves the other dimension')
  width, height = geometry.resize('left', from, from + vector.create(0.05, 0, 0), content, 1000)
  expect.near(width, 750, 1e-4, 'the left edge dragged right narrows')
  width, height = geometry.resize('top-left', from, from - vector.create(0.05, 0.05, 0), content, 1000)
  expect.near(width, 850, 1e-4, 'the corner widens')
  expect.near(height, 650, 1e-4, 'and heightens')
end)

test('each region moves its own edges, and the scale handle moves those of its corner', function()
  local edges = geometry.edges 'top'
  expect.equal(edges.horizontal, nil, 'an edge leaves the other dimension about its middle')
  expect.equal(edges.vertical, 'top')
  edges = geometry.edges 'scale'
  expect.equal(edges.horizontal, 'right', 'the scale handle keeps the left edge')
  expect.equal(edges.vertical, 'bottom', 'and the top one')
end)

-- The scale handle's centre, in the frame that the panel has at the start, once the panel has scaled about its top-left
-- corner by a factor, with what hangs below it.
local function handleAt(frame: geometry.Shape, factor: number): vector
  local scaled = shape {
    width = frame.width * factor,
    height = frame.height * factor,
    below = frame.below * factor,
    curve = frame.curve / factor,
    axis = frame.axis,
  }
  local pose = curved.anchored({
    pose = lovr.math.newMat4(),
    width = frame.width,
    height = frame.height,
    curve = frame.curve,
    axis = frame.axis,
    edges = geometry.edges 'scale',
  }, scaled.width, scaled.height, scaled.curve)
  local handle = geometry.build(scaled, 4).handle
  local x, y, z = pose:mul(handle.x, handle.y, handle.z)
  return vector.create(x, y, z)
end

test('a drag of the scale handle scales the panel to where the handle meets the ray', function()
  for label, frame in
    {
      flat = shape(),
      hung = shape { below = 0.1 },
      bent = shape { curve = 1.2 },
      away = shape { curve = -1.2 },
      tilted = shape { curve = 0.9, axis = 0.7 },
    }
  do
    local built = geometry.build(frame, 4)
    local u, v = geometry.scaleHandle(frame)
    local eye = vector.create(0.2, 0.1, 1.5)
    local track = assert(geometry.track(frame, built, vector.create(u, v, 0), eye))
    for _, factor in { 0.4, 0.8, 1, 1.3, 1.9 } do
      local handle = handleAt(frame, factor)
      local given = geometry.scale(track, eye, vector.normalize(handle - eye))
      expect.near(given, factor, 2e-3, `{label}: the factor whose handle the ray meets`)
    end
  end
end)

test(
  'a drag of the scale handle past the still corner keeps a positive factor, and an eye on it has no drag',
  function()
    local frame = shape()
    local built = geometry.build(frame, 4)
    local u, v = geometry.scaleHandle(frame)
    local eye = vector.create(0, 0, 1)
    local track = assert(geometry.track(frame, built, vector.create(u, v, 0), eye))
    local beyond = vector.normalize(vector.create(-2, 1, 0) - eye)
    expect.truthy(geometry.scale(track, eye, beyond) > 0, 'the panel never turns inside out')
    expect.equal(geometry.track(frame, built, vector.create(u, v, 0), built.handle), nil, 'an eye at the handle')
  end
)

test('a ray from in front meets the frame beyond the panel, and one from behind a flat panel does not', function()
  local frame = shape()
  local built = geometry.build(frame, 4)
  local u, v = geometry.hit(frame, built, vector.create(0.51, 0, 1), vector.create(0, 0, -1))
  expect.near(u :: number, 1.01, 1e-4, 'the hit extends past the edge')
  expect.near(v :: number, 0.25, 1e-4)
  expect.equal((geometry.hit(frame, built, vector.create(0, 0, -1), vector.create(0, 0, 1))), nil, 'from behind')
  local bent = geometry.build(shape { curve = 1 }, 4)
  local placed = geometry.place(bent.surface, vector.create(-0.01, 0.25, 0))
  expect.truthy(placed.z > 0, 'a curved edge follows the arc towards the viewer')
end)

test("the scale handle's hit radius is the radius it is drawn at", function()
  local frame = shape()
  local u, v, radius = geometry.scaleHandle(frame)
  expect.near(radius, frame.band * 1.25 / 2, 1e-12, 'a diameter a little more than the frame is thick')
  expect.equal(geometry.region(frame, u + radius * 0.99, v), 'scale', 'just inside the drawn sphere')
  expect.equal(geometry.region(frame, u + radius * 1.01, v), nil, 'just outside it')
end)

test('a built shape places its edges once, and only a changed shape differs', function()
  local frame = shape()
  local built = geometry.build(frame, 4)
  expect.equal(#built.lines, 4, 'four edges')
  expect.equal(#built.lines[1], 2, 'a flat edge is one segment')
  local curvedBuilt = geometry.build(shape { curve = 1 }, 4)
  expect.equal(#curvedBuilt.lines[1], 5, 'a curved edge is divided into its segments')
  expect.truthy(geometry.same(frame, shape()), 'equal fields are the same shape')
  expect.falsy(geometry.same(frame, shape { band = 0.021 }), 'another thickness is not')
end)

return test
