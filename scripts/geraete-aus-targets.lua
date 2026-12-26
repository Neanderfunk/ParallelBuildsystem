-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Liest eine Target-Datei von Gluon und gibt je Geraet eine Zeile aus:
--   Image-Name <Tab> OpenWrt-Profil <Tab> broken|-
--
--   lua geraete-aus-targets.lua <gluon-verzeichnis> <target>
--
-- Bildet nur nach, was die Target-Dateien aufrufen (device, defaults,
-- include); alles andere (packages, config ...) laeuft ins Leere. Ob ein
-- Geraet gebaut wurde, entscheidet geraeteliste.py an den fertigen Images.
-- Lua 5.1 wie Gluon (setfenv).

local dir, target = arg[1], arg[2]
local defaults = {}

local function merge(a, b)
	local r = {}
	for k, v in pairs(a or {}) do r[k] = v end
	for k, v in pairs(b or {}) do r[k] = v end
	return r
end

local env = setmetatable({}, { __index = function() return function() end end })
env.ipairs, env.pairs, env.table, env.string = ipairs, pairs, table, string
env.env = setmetatable({ BROKEN = '1', GLUON_DEPRECATED = 'full' }, { __index = function() return '' end })
env.istrue = function(v) return (tonumber(v) or 0) > 0 end

function env.defaults(options)
	defaults = merge(defaults, options)
end

function env.device(image, name, options)
	options = merge(defaults, options)
	print(table.concat({ image, name or '', options.broken and 'broken' or '-' }, '\t'))
end

function env.include(name)
	local f = assert(loadfile(dir .. '/targets/' .. name))
	setfenv(f, env)
	return f()
end

env.include(target)
