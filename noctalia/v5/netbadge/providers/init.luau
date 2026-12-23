--!strict
-- Ordered list of built-in VPN providers. Adding a new VPN requires one pure module in
-- providers/ and one entry here.

local model = require("../model.luau")
local tailscale = require("./tailscale.luau")
local easytier = require("./easytier.luau")

local providers: { model.Provider } = {
	tailscale,
	easytier,
}

return providers
