-- Shared by the two native PassWall update jobs under their sub_rule lock.
local api = require "luci.passwall.api"
local fs, quote = api.fs, api.util.shellquote
local M = {}

-- A scheduled fetch may span a LuCI edit. Do not revert, commit or restart
-- over staged changes, or publish a result for a superseded configuration.
function M.guard()
	local path = "/etc/config/passwall"
	local before = fs.readfile(path)
	return function()
		if not before or fs.readfile(path) ~= before or
		   (fs.stat("/tmp/.uci/passwall", "size") or 0) > 0 or
		   fs.access("/var/run/uci/passwall") or
		   api.sys.call("for f in /var/run/rpcd/uci-*/passwall; do [ ! -s \"$f\" ] || exit 1; done") ~= 0 then
			api.log("配置正在更改，跳过本次维护。")
			return false
		end
		return true
	end
end

-- Keep private URLs out of arguments and logs. Direct connections still
-- resolve through the managed system stub. Do not fall back from SOCKS.
function M.download(url, file, mode, limit, extra)
	if not url or not url:match("^https://") or url:find('[%c"\\]') then return 3, 0 end
	local run = api.exec_call
	local local_proxy = api.uci_get_c("@global[0]", "localhost_proxy") == "1"
	local via = ""
	if mode == "direct" then
		via = "--noproxy '*'"
		if local_proxy then run = api.exec_call_as_direct end
	elseif mode == "proxy" or (not local_proxy and api.uci_get_c("@global[0]", "enabled") == "1") then
		local socks = api.get_cache_var("GLOBAL_SOCKS_server")
		if not socks or socks == "" then return 7, 0 end
		via = "-x " .. quote("socks5h://" .. socks)
	end

	local conf = api.trim(api.sys.exec("mktemp /tmp/passwall-url.XXXXXX") or "")
	if conf == "" then return 23, 0 end
	local line = 'url = "' .. url .. '"\n'
	if fs.writefile(conf, line) ~= #line then fs.unlink(conf); return 23, 0 end
	local rc, out = run(table.concat({
		"curl -q -fsL --proto '=https' --proto-redir '=https' --max-redirs 5",
		"--connect-timeout 5 --max-time 120 --retry 1 --retry-max-time 120",
		"--max-filesize", tostring(limit), "-H 'Accept-Encoding: identity'",
		"--dump-header - -w '\\n%{http_code}'", via, extra or "",
		"--config", quote(conf), "-o", quote(file)
	}, " "))
	fs.unlink(conf)
	local header, code = (out or ""):match("^(.*)\n(%d%d%d)$")
	code = tonumber(code) or 0
	if rc ~= 0 or code ~= 200 then return rc ~= 0 and rc or 22, code end
	-- Ignore redirect/proxy headers, including their Content-Length.
	header = header:gsub("\r", ""):gsub("^.*\nHTTP/", "HTTP/")
	local size = fs.stat(file, "size") or 0
	local length = header:lower():match("\ncontent%-length:%s*(%d+)")
	if size == 0 or size > limit or (length and size ~= tonumber(length)) then return 18, code end
	return 0, code, header
end

-- Download and parse in RAM. Copy only changed, verified files to a sibling
-- before replacing them by rename. A failed copy leaves the live path intact.
function M.replace(source, target, guard)
	if guard and not guard() then return false end
	local tmp = target .. ".passwall-new"
	fs.unlink(tmp)
	local ok = api.sys.call("cp " .. quote(source) .. " " .. quote(tmp) ..
		" && cmp -s " .. quote(source) .. " " .. quote(tmp)) == 0
	if not ok or (guard and not guard()) or not os.rename(tmp, target) then
		fs.unlink(tmp)
		return false
	end
	-- An interrupted publication must never authorize an unverified list.
	-- A missing or mismatched digest selects the immutable firmware copy.
	if target == "/usr/share/passwall/rules/chnlist" or target == "/usr/share/passwall/rules/gfwlist" then
		local digest = api.sys.exec("sha256sum " .. quote(source)):match("^(%x+)")
		if not digest or #digest ~= 64 or fs.writefile(tmp, digest .. "\n") ~= 65 or
		   not os.rename(tmp, target .. ".sha256") then
			fs.unlink(tmp)
			return false
		end
	end
	return true
end

-- A well-formed replacement can still lack a user's category. Preflight
-- only locally converted tags still referenced by shunt rules, skipping
-- dormant upstream examples and the text-derived GFW fallback.
function M.check_tags(kind, candidate)
	local cache = api.CACHE_PATH .. "/singbox_srss/"
	if not fs.access(cache) then return true end
	local tags = {}
	api.uci_foreach_c("shunt_rules", function(rule)
		local items = rule[kind == "geoip" and "ip_list" or "domain_list"] or ""
		for item in items:gmatch("[^\r\n]+") do
			local tag = api.trim(item):match("^" .. kind .. ":(.+)$")
			if tag and fs.access(cache .. kind .. "-" .. tag .. ".srs") then tags[tag] = true end
		end
	end)
	local tool = api.finded_com("geoview")
	local output = candidate .. ".srs"
	for tag in pairs(tags) do
		fs.unlink(output)
		local ok = tool and api.sys.call(quote(tool) .. " -lowmem=true -action convert -type " .. kind ..
			" -input " .. quote(candidate) .. " -list " .. quote(tag) .. " -output " .. quote(output)) == 0
		local size = fs.stat(output, "size") or 0
		fs.unlink(output)
		if not ok or size == 0 then return false end
	end
	return true
end

function M.enough(path, count)
	if count < 1 then return false end
	local old = io.open(path)
	if not old then return true end
	local total = 0
	for _ in old:lines() do total = total + 1 end
	old:close()
	-- Reject large unexplained drops even on a clean HTTP 200 response.
	return count >= total * 0.75
end

return M
