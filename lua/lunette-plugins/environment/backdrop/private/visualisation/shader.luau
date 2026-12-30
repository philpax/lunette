-- The shaders and templates of the control panel's two views. The skyline is one instanced draw and the marks of the sky
-- model are another: the vertex stage places a unit template for each column or mark from numbers that `scene` prepares.
-- The skyline's coordinates are its volume's, with x right, y up, and z out of the panel. Colours are linear light.
local model = require '../rendering/model'
local scene = require './scene'

local shader = {}

export type Template = { read vertices: { { number } }, read indices: { number } }

-- Segments around a mark, and rings in each of its two caps.
local SEGMENTS = 32
local RINGS = SEGMENTS / 2

-- What the vertex stage places, as `viewShape` selects it: a shape in the colour of the pass, the columns and caps of the
-- skyline, or the marks. They share one shader because each shader takes milliseconds to compile, however short it is,
-- and the panel's first frame waits for it.
shader.PLAIN = 0
shader.SKYLINE = 1
shader.MARKS = 2

local VERTEX = [[
  uniform int viewShape;
  // How much a dialog's scrim keeps of a colour, and the opacity.
  uniform vec2 viewShown;

  // The scrim scales the encoded colour, as it does the colours of a pass.
  vec4 shown(vec3 color, float alpha) {
    vec3 encoded = linearToGamma(clamp(color, 0., 1.)) * viewShown.x;
    return vec4(gammaToLinear(encoded), clamp(alpha, 0., 1.) * viewShown.y);
  }

  const int BANDS = {BANDS};
  const int COLUMNS = {COLUMNS};
  const float ROWS = {ROWS}.;
  // The fraction of each band's slot between its columns and the next band's.
  const float GAP = .25;

  // The volume's width, height, and depth, and the count of rows that hold a sample.
  uniform vec4 skylineSize;
  uniform vec4 skylineLevels[{LEVEL_VECTORS}];
  uniform vec4 skylineCaps[{CAP_VECTORS}];
  uniform vec3 skylineBass;
  uniform vec3 skylineMid;
  uniform vec3 skylineTreble;

  // Each band is a pair of columns, left channel then right, rising up the panel by level. The newest row is at the
  // front of the volume, and older rows recede toward the panel, fading. A cap marks the analysed level the newest row
  // is moving toward. Older rows are nearer the panel and more transparent, so they draw first, and the caps draw last.
  vec3 skyline() {
    float width = skylineSize.x;
    float height = skylineSize.y;
    float slot = width / float(BANDS);
    float side = slot * (1. - GAP) * .5;
    float spacing = skylineSize.z / ROWS;
    int columns = int(skylineSize.w) * COLUMNS;
    vec3 centre;
    vec3 size;
    if (InstanceIndex < columns) {
      int index = columns - 1 - InstanceIndex;
      int band = index % COLUMNS / 2;
      float row = float(index / COLUMNS);
      float level = skylineLevels[index / 4][index % 4];
      float tall = height * max(level, .01);
      centre.x = (float(band) + .5) * slot - width * .5 + (float(index % 2) - .5) * side;
      centre.y = (tall - height) * .5;
      centre.z = skylineSize.z - (row + .5) * spacing;
      size = vec3(side * .9, tall, spacing * .6);
      vec3 color = band < 3 ? skylineBass : band < 6 ? skylineMid : skylineTreble;
      Color = shown(color * (.35 + .65 * level), 1. - .85 * row / ROWS);
    } else {
      int band = InstanceIndex - columns;
      float level = skylineCaps[band / 4][band % 4];
      float thickness = height * .012;
      centre.x = (float(band) + .5) * slot - width * .5;
      centre.y = height * (level - .5) + thickness * .5;
      centre.z = skylineSize.z - spacing * .5;
      // A silent band has no cap, and a box without a size covers no pixel.
      size = level > 0. ? vec3(side * 2., thickness, spacing * .8) : vec3(0.);
      Color = shown(vec3(1.), 1.);
    }
    return centre + VertexPosition.xyz * size;
  }

  // Three slots per mark: one end and the radius, the other end, and the colour.
  uniform vec4 marks[{MARK_VECTORS}];

  // Stretches the template's two caps to a mark's ends, so a mark whose ends meet is a ball.
  vec3 mark() {
    int base = InstanceIndex * 3;
    vec3 from = marks[base].xyz;
    vec3 to = marks[base + 1].xyz;
    vec4 color = marks[base + 2];
    vec3 along = to - from;
    float reach = length(along);
    vec3 z = reach > 0. ? along / reach : vec3(0., 0., 1.);
    vec3 x = normalize(cross(abs(z.y) < .9 ? vec3(0., 1., 0.) : vec3(1., 0., 0.), z));
    vec3 outward = mat3(x, cross(z, x), z) * VertexPosition.xyz;
    Normal = NormalMatrix * outward;
    Color = shown(color.rgb, color.a);
    return mix(from, to, VertexUV.x) + outward * marks[base].w;
  }

  vec4 lovrmain() {
    if (viewShape == {PLAIN}) {
      return DefaultPosition;
    }
    return ClipFromLocal * vec4(viewShape == {SKYLINE} ? skyline() : mark(), 1.);
  }
]]

-- The vertex stage, with room for this many marks.
function shader.vertex(capacity: number): string
  return (
    string.gsub(VERTEX, '{(%u[%u_]*)}', {
      PLAIN = tostring(shader.PLAIN),
      SKYLINE = tostring(shader.SKYLINE),
      BANDS = tostring(model.SPECTRUM_BANDS),
      COLUMNS = tostring(scene.COLUMNS),
      ROWS = tostring(scene.ROWS),
      LEVEL_VECTORS = tostring(math.ceil(scene.ROWS * scene.COLUMNS / 4)),
      CAP_VECTORS = tostring(math.ceil(model.SPECTRUM_BANDS / 4)),
      MARK_VECTORS = tostring(capacity * scene.MARK_NUMBERS / 4),
    })
  )
end

-- A light from above and to the left of the viewer shades the faces of the columns and marks.
shader.fragment = [[
  vec4 lovrmain() {
    float shade = .55 + .45 * max(dot(normalize(Normal), normalize(vec3(-.4, .7, .6))), 0.);
    return vec4(Color.rgb * shade, Color.a);
  }
]]

-- A box of size one about the origin. Its faces are in the order of LÖVR's own box, because translucent faces that
-- write depth show that order.
function shader.box(): Template
  local vertices: { { number } }, indices: { number } = {}, {}
  local function face(normal: vector, corners: { vector }): ()
    local first = #vertices
    for _, corner in corners do
      table.insert(vertices, { corner.x / 2, corner.y / 2, corner.z / 2, normal.x, normal.y, normal.z, 0, 0 })
    end
    for _, offset in { 1, 2, 3, 3, 2, 4 } do
      table.insert(indices, first + offset)
    end
  end
  local at = vector.create
  face(at(0, 0, -1), { at(-1, -1, -1), at(-1, 1, -1), at(1, -1, -1), at(1, 1, -1) })
  face(at(1, 0, 0), { at(1, 1, -1), at(1, 1, 1), at(1, -1, -1), at(1, -1, 1) })
  face(at(0, 0, 1), { at(1, -1, 1), at(1, 1, 1), at(-1, -1, 1), at(-1, 1, 1) })
  face(at(-1, 0, 0), { at(-1, 1, 1), at(-1, 1, -1), at(-1, -1, 1), at(-1, -1, -1) })
  face(at(0, -1, 0), { at(-1, -1, -1), at(1, -1, -1), at(-1, -1, 1), at(1, -1, 1) })
  face(at(0, 1, 0), { at(-1, 1, -1), at(-1, 1, 1), at(1, 1, -1), at(1, 1, 1) })
  return { vertices = vertices, indices = indices }
end

-- A unit ball split at its equator into the caps of a rod along z. A vertex's position is also its normal, and its u
-- tells which end it belongs to.
function shader.mark(): Template
  local vertices: { { number } }, indices: { number } = {}, {}
  -- Rings run from the pole of the first end to the pole of the second, and both ends have a ring on the equator.
  for ring = 0, RINGS * 2 + 1 do
    local last = ring > RINGS
    local polar = (if last then ring - 1 else ring) / RINGS * math.pi / 2
    for segment = 0, SEGMENTS do
      local around = segment / SEGMENTS * 2 * math.pi
      local x, y, z = math.sin(polar) * math.cos(around), math.sin(polar) * math.sin(around), -math.cos(polar)
      table.insert(vertices, { x, y, z, x, y, z, if last then 1 else 0, 0 })
    end
  end
  for ring = 0, RINGS * 2 do
    for segment = 1, SEGMENTS do
      local near = ring * (SEGMENTS + 1) + segment
      local far = near + SEGMENTS + 1
      for _, index in { near, near + 1, far, far, near + 1, far + 1 } do
        table.insert(indices, index)
      end
    end
  end
  return { vertices = vertices, indices = indices }
end

return shader
