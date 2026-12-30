-- Names the plugin instances that have not activated, so the reference run fails rather than leaving out the bindings
-- of a plugin that could not start, or of a child activation still waiting for its provider.

local lunette = require '@lunette'

local readiness = {}

-- Answers one problem for each instance other than `own` that is not active, in snapshot order.
function readiness.problems(snapshot: lunette.PluginRuntimeSnapshot, own: string?): { string }
  local problems: { string } = {}
  for _, instance in snapshot.instances do
    if instance.id ~= own and instance.state ~= 'active' then
      local problem = `{instance.name} (instance {instance.id}) is {instance.state}`
      local diagnostic = instance.diagnostic
      if diagnostic then
        problem ..= ': ' .. diagnostic
      end
      problems[#problems + 1] = problem
    end
  end
  return problems
end

return readiness
