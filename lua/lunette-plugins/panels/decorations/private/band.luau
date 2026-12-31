-- How large a titlebar is beside its panel. The bar measures a fixed number of the panel's content units, as a desktop
-- titlebar measures a fixed number of pixels, so it grows and shrinks with a scale and stays as it is in a resize.
local uiHost = require '@lunette-contracts/ui-host'

local band = {}

-- The bar's popups open at its scale. Beyond three times its usual size, one no longer fits in view from where a user
-- reaches the panel.
band.LARGEST = 3

-- The scale of the bar on a panel that shows its content `magnification` times larger than a panel at its usual size.
-- The bar shrinks until its title is as large as a caption, the smallest text that a user is meant to read, so that a
-- small or dense panel can still be read, moved, and closed.
function band.scale(magnification: number, theme: uiHost.Theme): number
  local least = math.min(1, theme.type.caption.size / theme.type.heading.size)
  return math.clamp(magnification, least, band.LARGEST)
end

return band
