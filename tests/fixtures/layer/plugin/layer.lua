-- A plugin with no permissions layering the sidebar, as a user's section plugin would.
maki.api.set_slot("sidebar.sections", function(prev, list)
  return prev(list)
end)

local slot = maki.api.get_slots()["sidebar.sections"]
local price = slot and slot.capability
maki.ui.flash("sidebar.sections costs " .. (price and #price .. " permissions" or "everything"))
