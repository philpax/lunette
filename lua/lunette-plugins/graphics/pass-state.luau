-- Restores a renderer's pass state and transform, including when rendering raises.
local passState = {}

-- Calls render with the values that follow it, which saves a caller that draws on every frame a closure. The pops cannot
-- raise: each matches a push made here, so the stack is balanced.
function passState.withRestore<A...>(pass: Pass, render: (A...) -> (), ...: A...): ()
  pass:push 'state'
  pass:push 'transform'
  local ok, failure = (pcall :: any)(render, ...)
  pass:pop 'transform'
  pass:pop 'state'
  if not ok then
    error(failure, 0)
  end
end

return passState
