-- The surface that a titled panel's header stands for, which its context menu and its Settings sections act on: the
-- surface that an attached panel, such as a window's titlebar, directs its grab to, or the panel's own.

local vocabulary = require '@lunette-contracts/vocabulary'

local subject = {}

function subject.of(own: vocabulary.Surface?): vocabulary.Surface?
  if own == nil then
    return nil
  end
  local redirect = own.grabTarget
  local target = if redirect then redirect(own) else nil
  return target or own
end

return subject
