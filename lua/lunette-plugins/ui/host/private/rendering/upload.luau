-- Uploads immutable data, and records instanced draws with aligned uniform-buffer ranges.

local upload = {}

export type Layout = {
  name: string,
  slots: number,
  batch: number,
  bytes: number,
  stride: number,
}

function upload.layout(name: string, slots: number, batch: number): Layout
  local bytes = slots * batch * 16
  local align = math.max(16, lovr.graphics.getLimits().uniformBufferAlign)
  return { name = name, slots = slots, batch = batch, bytes = bytes, stride = math.ceil(bytes / align) * align }
end

-- Makes a buffer that holds the first `slots` vec4 slots of the data, for a storage buffer or for one uniform block. The
-- rules of `upload.buffer` apply to it.
function upload.whole(data: { number }, slots: number): Buffer
  local buffer = lovr.graphics.newBuffer('vec4', slots)
  local ok, failure = pcall(function(): ()
    buffer:setData(data, 1, 1, slots)
  end)
  if not ok then
    buffer:release()
    error(failure, 0)
  end
  return buffer
end

-- Makes a buffer that holds the instance data. The caller releases it. Pass:send retains it until the pass is submitted,
-- so nothing writes to a buffer again after a draw used it.
function upload.buffer(layout: Layout, data: { number }, total: number): Buffer
  local batches = math.ceil(total / layout.batch)
  local buffer = lovr.graphics.newBuffer('vec4', ((batches - 1) * layout.stride + layout.bytes) / 16)
  local ok, failure = pcall(function(): ()
    if layout.stride == layout.bytes then
      buffer:setData(data, 1, 1, total * layout.slots)
    else
      local first = 0
      while first < total do
        local count = math.min(layout.batch, total - first)
        buffer:setData(
          data,
          first / layout.batch * layout.stride / 16 + 1,
          first * layout.slots * 4 + 1,
          count * layout.slots
        )
        first += count
      end
    end
  end)
  if not ok then
    buffer:release()
    error(failure, 0)
  end
  return buffer
end

-- Records the draws of the instances that a buffer from `upload.buffer` holds.
function upload.draw(layout: Layout, pass: Pass, mesh: Mesh, transform: Mat4, buffer: Buffer, total: number): ()
  local first = 0
  while first < total do
    local count = math.min(layout.batch, total - first)
    pass:send(layout.name, buffer, first / layout.batch * layout.stride, layout.bytes)
    pass:draw(mesh, transform, count)
    first += count
  end
end

-- Uploads instances and records their draws for one frame.
function upload.once(layout: Layout, pass: Pass, mesh: Mesh, transform: Mat4, data: { number }, total: number): ()
  if total == 0 then
    return
  end
  local buffer = upload.buffer(layout, data, total)
  local ok, failure = pcall(upload.draw, layout, pass, mesh, transform, buffer, total)
  buffer:release()
  if not ok then
    error(failure, 0)
  end
end

return upload
