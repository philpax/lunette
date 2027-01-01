-- The toolkit shaders: instanced rounded boxes with sides, borders, edge bevels, and clipping, and clipped MSDF text.
-- Panel coordinates reach the shaders in metres from the top-left corner, with y down; the panel pose maps the
-- panel's centre to the world, with y up and z towards the viewer.

local shader = {}

-- Seven vec4 slots per box. 128 boxes fill 14336 bytes, inside the 16384-byte uniform range that Vulkan guarantees.
shader.SLOTS = 7
shader.BATCH = 128

-- A curved panel is a cylinder of radius 1 / |curve|, as shape.luau describes it: a positive curve puts its centre on
-- the viewer's side and a negative one behind. Its axis is turned from the panel's vertical by an angle whose cosine
-- and sine arrive in panelCurve.zw. Across the axis, panel coordinates are arc length from the panel's centre line,
-- and elevation is along the surface normal towards the viewer.
--
-- A panel's settings lie in one block that every toolkit shader declares alike, so a pass that switches between them
-- keeps the block that it was sent. `renderer.settings` writes it.
local PANEL = [[
  uniform Panel {
    // The width, the height, and how far the whole panel is faded out.
    vec4 panelSize;
    // The curve, whether boxes are drawn on the grid that bends, and the axis's cosine and sine.
    vec4 panelCurve;
    // A scrim over a panel that a dialog blocks: an sRGB colour and how far every colour moves towards it.
    vec4 panelScrim;
    vec4 edgeLight;
    vec4 edgeDark;
  };
]]
shader.PANEL_SLOTS = 5

local BEND = PANEL
  .. [[
  vec3 bend(float x, float y, float z) {
    float curve = panelCurve.x;
    if (curve == 0.) {
      return vec3(x, y, z);
    }
    float c = panelCurve.z;
    float s = panelCurve.w;
    float bx = c * x + s * y;
    float by = -s * x + c * y;
    float radius = 1. / curve;
    float angle = bx * curve;
    float px = (radius - z) * sin(angle);
    return vec3(c * px - s * by, s * px + c * by, radius - (radius - z) * cos(angle));
  }
]]

local COMMON = BEND
  .. [[
  uniform Boxes {
    vec4 boxes[BOX_VECTORS];
  };

  // Negative inside a rectangle of half extents `extent` with corner radius `r`, centred on the origin.
  float roundedBox(vec2 p, vec2 extent, float r) {
    vec2 q = abs(p) - extent + r;
    return length(max(q, 0.)) + min(max(q.x, q.y), 0.) - r;
  }
]]

local function substitute(source: string): string
  return (string.gsub(COMMON .. source, 'BOX_VECTORS', tostring(shader.SLOTS * shader.BATCH)))
end

-- Template vertices: position.xy is the corner's sign, position.z is 1 on the top face and 0 at the bottom of a
-- side, and UV is the rounding direction from the corner's centre. A side vertex has a normal with no z.
shader.boxVertex = substitute [[
  out vec2 boxLocal;
  out vec2 boxPanel;
  out float boxSide;
  flat out int boxIndex;

  vec4 lovrmain() {
    int base = InstanceIndex * 7;
    vec4 rect = boxes[base];
    vec4 shape = boxes[base + 1];
    vec2 extent = rect.zw * .5;
    float r = min(shape.z, min(extent.x, extent.y));
    // The grid template for curved panels spans the box in UV and is shaped by the fragment stage.
    vec2 p = panelCurve.y > .5 ? VertexUV * extent : VertexPosition.xy * (extent - r) + VertexUV * r;
    float z = shape.x - (1. - VertexPosition.z) * shape.y;
    // Rotation turns the box about its centre in the panel plane; the fragment stage shapes it unrotated.
    float angle = boxes[base + 6].y;
    vec2 turned = vec2(cos(angle) * p.x - sin(angle) * p.y, sin(angle) * p.x + cos(angle) * p.y);
    vec2 panel = rect.xy + extent + turned;
    boxLocal = p;
    boxPanel = panel;
    boxSide = 1. - abs(VertexNormal.z);
    boxIndex = InstanceIndex;
    vec3 local = bend(panel.x - panelSize.x * .5, panelSize.y * .5 - panel.y, z);
    return ClipFromLocal * vec4(local, 1.);
  }
]]

shader.boxFragment = substitute [[
  in vec2 boxLocal;
  in vec2 boxPanel;
  in float boxSide;
  flat in int boxIndex;

  vec4 lovrmain() {
    int base = boxIndex * 7;
    vec4 rect = boxes[base];
    vec4 shape = boxes[base + 1];
    vec4 clip = boxes[base + 5];
    vec4 flags = boxes[base + 6];
    if (boxPanel.x < clip.x || boxPanel.y < clip.y || boxPanel.x > clip.z || boxPanel.y > clip.w) {
      discard;
    }
    vec4 color;
    if (boxSide > .5) {
      color = boxes[base + 4];
    } else {
      vec2 extent = rect.zw * .5;
      float r = min(shape.z, min(extent.x, extent.y));
      float d = roundedBox(boxLocal, extent, r);
      float aa = max(fwidth(d), 1e-6);
      // The grid template is rectangular, so the rounded corners are cut here.
      if (panelCurve.y > .5 && d > aa * .5) {
        discard;
      }
      color = boxes[base + 2];
      if (shape.w > 0.) {
        vec4 border = boxes[base + 3];
        float t = clamp((d + shape.w) / aa + .5, 0., 1.);
        color = mix(color, vec4(border.rgb, 1.), t * border.a);
      }
      if (flags.x > 0.) {
        // The light edge runs along the top of the face and the dark edge along the bottom, as on a key lit from
        // above. Panel y grows downward, so the top edge has negative local y.
        float edge = clamp((d + flags.x) / aa + .5, 0., 1.);
        vec2 q = abs(boxLocal) - extent + r;
        vec2 outward = q.x > 0. && q.y > 0. ? normalize(q) * sign(boxLocal) : (q.x > q.y ? vec2(sign(boxLocal.x), 0.) : vec2(0., sign(boxLocal.y)));
        float light = clamp(-outward.y, 0., 1.);
        float dark = clamp(outward.y, 0., 1.);
        color.rgb = mix(color.rgb, edgeLight.rgb, edge * light * edgeLight.a);
        color.rgb = mix(color.rgb, edgeDark.rgb, edge * dark * edgeDark.a);
      }
    }
    if (color.a <= 0.) {
      discard;
    }
    color.rgb = mix(color.rgb, panelScrim.rgb, panelScrim.a);
    return vec4(gammaToLinear(color.rgb), color.a * (1. - panelSize.z));
  }
]]

-- Four vec4 slots per image, which is one draw, because each image has a texture of its own.
shader.IMAGE_SLOTS = 4

local IMAGE = [[
  uniform Image {
    vec4 imageRect;
    vec4 imageClip;
    // Linear, unlike the colours of boxes and glyphs, because it multiplies a texture that sampling makes linear.
    vec4 imageTint;
    vec4 imageElevation;
  };
]]

-- Template vertices span 0 to 1 in UV, or -1 to 1 on the grid that bends. The draw transform applies the panel pose and
-- enclosing transforms.
shader.imageVertex = BEND
  .. IMAGE
  .. [[
  out vec2 imagePanel;
  out vec2 imageUV;

  vec4 lovrmain() {
    imageUV = panelCurve.y > .5 ? VertexUV * .5 + .5 : VertexUV;
    imagePanel = imageRect.xy + imageUV * imageRect.zw;
    vec3 local = bend(imagePanel.x - panelSize.x * .5, panelSize.y * .5 - imagePanel.y, imageElevation.x);
    return ClipFromLocal * vec4(local, 1.);
  }
]]

-- Five vec4 slots per glyph: the quad's panel rectangle, its atlas rectangle, its colour, its clip, and its
-- elevation. They lie in a storage buffer, which has no small limit, so the glyphs of a page are one draw. Only the vertex
-- stage reads them. Boxes stay in uniform buffers, because every fragment of a box reads its slots.
shader.GLYPH_SLOTS = 5

-- Instanced glyph quads from the native glyph atlas. Template vertices span 0 to 1 in x and y, y down.
shader.glyphVertex = BEND
  .. [[
  readonly buffer Glyphs {
    vec4 glyphs[];
  };

  out vec2 glyphPanel;
  out vec2 glyphUV;
  out vec4 glyphColor;
  flat out vec4 glyphClip;

  vec4 lovrmain() {
    int base = InstanceIndex * 5;
    vec4 rect = glyphs[base];
    vec4 uv = glyphs[base + 1];
    glyphColor = glyphs[base + 2];
    glyphClip = glyphs[base + 3];
    float z = glyphs[base + 4].x;
    vec2 corner = VertexPosition.xy;
    vec2 panel = rect.xy + corner * rect.zw;
    glyphPanel = panel;
    glyphUV = mix(uv.xy, uv.zw, corner);
    vec3 bent = bend(panel.x - panelSize.x * .5, panelSize.y * .5 - panel.y, z);
    return ClipFromLocal * vec4(bent, 1.);
  }
]]

local GLYPH_FRAGMENT = PANEL
  .. [[
  in vec2 glyphPanel;
  in vec2 glyphUV;
  in vec4 glyphColor;
  flat in vec4 glyphClip;

  float median(float r, float g, float b) {
    return max(min(r, g), min(max(r, g), b));
  }

  vec4 lovrmain() {
    if (glyphPanel.x < glyphClip.x || glyphPanel.y < glyphClip.y || glyphPanel.x > glyphClip.z || glyphPanel.y > glyphClip.w) {
      discard;
    }
    vec3 msdf = getPixel(ColorTexture, glyphUV).rgb;
    float sdf = median(msdf.r, msdf.g, msdf.b);
    vec2 screenTexSize = vec2(1.) / fwidth(glyphUV);
    float range = max(.5 * dot(vec2(GLYPH_RANGE), screenTexSize), 1.);
    float alpha = clamp(range * (sdf - .5) + .5, 0., 1.);
    if (alpha <= 0.) {
      discard;
    }
    // Instance colours are sRGB, as box colours are, and the pass blends in linear space.
    vec3 tinted = mix(glyphColor.rgb, panelScrim.rgb, panelScrim.a);
    return vec4(gammaToLinear(tinted), glyphColor.a * alpha * (1. - panelSize.z));
  }
]]

-- The field's range in texture coordinates, the same across and down a page, sets the edge width from screen-space
-- derivatives on each axis, so edges stay antialiased at any distance and at grazing angles.
function shader.glyphFragment(range: number): string
  return (string.gsub(GLYPH_FRAGMENT, 'GLYPH_RANGE', string.format('%.9f', range)))
end

-- Images sample their texture, multiplied by the tint, and clip in panel coordinates.
shader.imageFragment = PANEL
  .. IMAGE
  .. [[
  in vec2 imagePanel;
  in vec2 imageUV;

  vec4 lovrmain() {
    if (imagePanel.x < imageClip.x || imagePanel.y < imageClip.y || imagePanel.x > imageClip.z || imagePanel.y > imageClip.w) {
      discard;
    }
    vec4 color = imageTint * getPixel(ColorTexture, imageUV);
    if (color.a <= 0.) {
      discard;
    }
    // The tint and texture are linear here, so the scrim's sRGB colour is converted first.
    color.rgb = mix(color.rgb, gammaToLinear(panelScrim.rgb), panelScrim.a);
    color.a *= 1. - panelSize.z;
    return color;
  }
]]

return shader
