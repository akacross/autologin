script_name("autologin")
script_author("akacross")
script_version("0.3.2")
script_url("http://akacross.net/")

-- SAMP-API layer. Two ways to get it, checked in order:
--   1. SAMPFUNCS.asi (+ CLEO.asi) already provide the SAMP Lua API - if
--      SAMPFUNCS is loaded, use it and skip the RakLua/SF.lua trio entirely
--      (fewer libs, less to keep in sync).
--   2. Otherwise load RakLua + SF.lua, which provide the same API WITHOUT
--      SAMPFUNCS/CLEO. These (RakLua/SF.lua/sampapi) are NOT downloaded by
--      autobind - the end user installs them as part of the base bundle;
--      a missing one is a hard prerequisite error, surfaced clearly here.
if not isSampfuncsLoaded() then
    local ok, err = pcall(function()
        local RakLua = require('RakLua')
        RakLua.defineSampLuaCompatibility()
        pcall(require, 'sflua')
    end)
    if not ok then
        print(("[autologin] SAMP compatibility libraries (RakLua/SF.lua/sampapi) are missing or broken: %s"):format(tostring(err)))
        print("[autologin] Install them, or run with SAMPFUNCS.asi + CLEO.asi. Script cannot continue.")
        return
    end
end

require "moonloader"
local ffi = require 'ffi'
local imgui = require 'akacross.mimgui'
local encoding = require 'encoding'
local sampev = require 'lib.samp.events'

encoding.default = 'CP1251'
local u8 = encoding.UTF8

local workingDir = getWorkingDirectory()

-- Exit gate. Set true in onScriptTerminate so the OnFrame draw callback stops
-- before the D3D teardown. docs/CRASH_ANALYSIS.md step 0 (the #7/#8/#9 family):
-- the fault fires on a plain /q quit, drawing into a device that is being
-- released, so a renderer that keeps running through teardown is the exposure.
-- carbCrosshair.lua:824 is the reference implementation.
local terminating = false

-- Old plaintext locations (game config folder) - used only for one-time migration.
local oldConfigPath   = workingDir .. '\\config\\'
local oldSettingsFile = oldConfigPath .. 'autologin.json'
local oldAccountsFile = oldConfigPath .. 'account.base'

-- New locations: accounts + settings live in Roaming AppData; the AES key lives
-- in Local AppData, deliberately apart from the account base (a leaked base file
-- can't be decrypted without the key).
local function secureDir(csidl)
	local p = getFolderPath(csidl)
	if not p or p == '' then p = workingDir .. '\\config' end -- fallback if AppData unavailable
	return p .. '\\autologin\\'
end
local appDataDir   = secureDir(0x1A) -- CSIDL_APPDATA (Roaming)
local keyDir       = secureDir(0x1C) -- CSIDL_LOCAL_APPDATA (Local)
local settingsFile = appDataDir .. 'autologin.json'
local accountsFile = appDataDir .. 'account.base'
local keyFile      = keyDir     .. 'autologin.key'

-- Password-encryption state (see the secure-storage section below).
local bit = require 'bit'
local crypto; do local ok, m = pcall(require, 'crypto_lua'); if ok then crypto = m end end
local SCRIPT_SECRET = 'autologin::akacross::v1' -- versioning salt; leave as-is
-- >>> PERSONALIZE THIS <<< It is mixed into your encryption key, so even someone
-- who copies your account.base + key files cannot decrypt them without also
-- knowing this value. Change it to anything unique and keep it private.
-- (Changing it later re-locks existing data; autologin will re-key from your
-- config\account.base.bak automatically, or you re-enter passwords once.)
local USER_SECRET   = 'YOURMOMNIGGA2272'
local dataKey       = nil   -- raw AES key, in memory only
local cryptoReady   = false -- set true by the self-test once AES round-trips

-- The script's logger (akacross.log), soft-required like everything below:
-- warnings to moonloader.log, info and above to logs\akacross.log as well.
-- Without lib/akacross, what used to be printed still is.
local logM; do
	local ok, m = pcall(require, 'akacross.log')
	if ok and type(m) == 'table' and m.setup then logM = m end
end
local log = logM and logM.setup{name = 'autologin'} or nil
local function logLine(level, message)
	if log then log[level]('%s', message) else print('[autologin] ' .. message) end
end

-- Shared cursor/input/player-lock owner (same file autobind uses). autologin
-- must stay loadable on its own, so a missing lib degrades to mimgui's old
-- always-on-cursor behaviour instead of failing the script.
local cursorM; do
	local ok, m = pcall(require, 'akacross.cursor')
	if ok and type(m) == 'table' then
		cursorM = m
	else
		logLine('warn', 'akacross.cursor not available (' .. tostring(m) .. '); falling back to unmanaged cursor.')
	end
end

--[[
    The shared theme, soft-required exactly like the cursor above.

    autologin must stay loadable on its own, so a missing lib/akacross does not
    fail the script - it simply wears ImGui's stock theme, which is what
    scriptHelper does for the same reason. That is why the 65-line
    apply_custom_style this replaces is GONE rather than kept as a fallback: a
    fallback would have to be maintained alongside the shared file, and the
    thing it was falling back to is a palette nobody is going to keep in step.

    NOT moved onto akacross.window, deliberately. This window has no NoMove and
    is dragged by ImGui's own title bar; adopting the registry's drawn bar means
    adopting its dragging too, and that is a bigger change than a restyle. The
    shared theme colours ImGui's bar anyway (TitleBg / TitleBgActive), so the
    window matches the family without changing how it is moved.
]]
local function optionalModule(name)
	local ok, m = pcall(require, name)
	if ok and type(m) == 'table' then return m end
	return nil, tostring(m)
end

local styleM  = optionalModule('akacross.style')
local windowM = optionalModule('akacross.window')
local scaleM  = optionalModule('akacross.scale')
local notification = optionalModule('akacross.notifications')

--[[
    THE MENU NEEDS THE SHARED RUNTIME; THE REST OF THE SCRIPT DOES NOT.

    Same split scriptHelper makes, and for the same reason. autologin's actual
    job is answering the server's login dialog, and that has no UI in it at all
    - it runs off the dialog handler and the stored account base. The account
    MANAGER is the part that needs a window, and a window here now means the
    registry: placement, dragging, Escape and the title bar all come from
    akacross.window rather than from four hand-rolled copies of them.

    So a stripped install loses the manager and keeps the logins, and says so
    once at startup instead of failing to load. `cursorM` is deliberately NOT in
    this list: it has always had a working fallback (mimgui's own always-on
    cursor) and the registry takes it as an optional argument.
]]
local menuAvailable = (styleM and windowM and scaleM) and true or false

-- autofps cyan #3ACFDE, the accent every mod in this folder opens on, and the
-- resting fill that goes with it. Both, because apply() gives them different
-- jobs: the bright one marks what is live, the dim one fills the large areas -
-- tabs, headers, hovers, borders, selection. With only the accent passed,
-- apply() uses it for both and the selected tab becomes a solid cyan bar with
-- the body text sitting on top of it.
local ACCENT = {0x3A / 255, 0xCF / 255, 0xDE / 255}
local ACCENT_DIM = {0x1C / 255, 0x6E / 255, 0x78 / 255}      -- the resting fill, #1C6E78
local TITLEBAR_FILL = imgui.ImVec4(0x1A / 255, 0x20 / 255, 0x29 / 255, 1.0)  -- #1A2029

--[[
    THE THREE PANEL COLOURS, AND WHY THEY ARE NOT THE THREE THIS FILE HAD.

    The bar and the theme moved onto the shared runtime; the page bodies did
    not, and they kept autologin's original GREEN - a #1E6549 highlight on the
    row you are logged in as, a #288E6E "list is empty" chip, and a #0C3428
    fill behind the detail panel. Nothing else in this folder is green, so the
    one window a player opens next to autobind or hud announced itself as a
    different program, under a title bar that said it was not.

    They are derived from the two accents above rather than written as three
    new literals, which is the same rule the rest of the family follows: change
    the accent and these move with it. The detail panel is the title bar's own
    #1A2029, slightly translucent, so the bar and the panel under it read as one
    surface rather than two greys that nearly match.
]]
local ROW_ACTIVE = imgui.ImVec4(ACCENT[1], ACCENT[2], ACCENT[3], 0.22)
local CHIP_BG    = imgui.ImVec4(ACCENT_DIM[1], ACCENT_DIM[2], ACCENT_DIM[3], 0.35)
local PANEL_BG   = imgui.ImVec4(0x1A / 255, 0x20 / 255, 0x29 / 255, 0.95)
local NO_BG      = imgui.ImVec4(0, 0, 0, 0)

-- Design size; the registry's sizer scales it and clamps it to the screen.
local WINDOW_W, WINDOW_H = 700, 500

local new, str, sizeof = imgui.new, ffi.string, ffi.sizeof

--[[
    A Lua string into a fixed char buffer. This mirrors setBuffer in
    akacross.functions rather than requiring it: autologin is written to stay
    loadable with lib/akacross missing entirely (see optionalModule above), and
    the account manager's two edit fields are not worth a hard dependency.

    What it replaced was `copy(editData.nick, "", sizeof(editData.nick))` -
    ffi.copy with a STRING source copies the requested count FROM THE STRING,
    so that asked for 128 bytes out of a 1-byte one. Zeroing first and copying
    at most size - 1 keeps the read inside `text`, the write inside `buf`, and
    the result NUL-terminated.
]]
local function setBuffer(buf, text)
    local size = sizeof(buf)
    ffi.fill(buf, size, 0)
    text = text ~= nil and tostring(text) or ''
    local n = #text
    if n > size - 1 then n = size - 1 end
    if n > 0 then ffi.copy(buf, text, n) end
    return buf
end

local ped, h = playerPed, playerHandle

local tSetData = {hidepass = true, delay = 500}
local tAccData = {}
local window = new.bool(false)
local pageId = 0
local selectAcc = -1
local sessionTime = 0
local activeAccIndex = -1
local currNick = ""
local loginDelay = new.int(500)
local dialogData = {check = false, id = -1, title = ''}
local dialogResponses = {}
local editAcc = false
local editData = {
	nick = new.char[128]("Nickname"),
	server = new.char[128]("IP:Port")
}

-- ===========================================================================
-- Secure password storage (AES-256 via crypto_lua)
-- Passwords are encrypted on disk and decrypted only in memory. The AES data
-- key is random per install, machine-wrapped (bound to this user + PC), and
-- kept in Local AppData separate from the base - so a leaked base file can't be
-- decrypted, and a leaked key file is useless on another system.
-- ===========================================================================

-- Byte-wise XOR against a repeating key stream (used to machine-wrap the key).
local function xorStream(data, keyBytes)
	local n = #keyBytes
	if n == 0 then return data end
	local out = {}
	for i = 1, #data do
		out[i] = string.char(bit.bxor(data:byte(i), keyBytes:byte((i - 1) % n + 1)))
	end
	return table.concat(out)
end

-- Deterministic per-system value: binds the stored key to this user + machine.
local function machineKey()
	local user = os.getenv('USERNAME') or os.getenv('USER') or 'user'
	local host = os.getenv('COMPUTERNAME') or 'pc'
	return crypto.sha256(user .. '|' .. host .. '|' .. USER_SECRET .. '|' .. SCRIPT_SECRET)
end

-- Load the machine-wrapped data key, or generate + persist one on first run.
-- Returns true only if a usable key is loaded or freshly generated AND persisted.
-- We never keep a generated key we couldn't write back, so encryption is only
-- ever enabled when the key is safely on disk for next session.
local function loadOrCreateDataKey()
	if type(crypto) ~= 'table' or type(crypto.aes_generate_key) ~= 'function' then return false end
	local mk = machineKey()
	local f = io.open(keyFile, 'rb')
	if f then
		local wrapped = f:read('*a'); f:close()
		if wrapped and #wrapped > 0 then
			local ok, key = pcall(function() return xorStream(crypto.base64_decode(wrapped), mk) end)
			if ok and key and #key > 0 then dataKey = key; return true end
		end
	end
	local ok, key = pcall(crypto.aes_generate_key)
	if not ok or not key then return false end
	local w = io.open(keyFile, 'wb')
	if not w then
		logLine('warn', 'could not open key file for writing at ' .. keyFile .. ' - encryption disabled this session.')
		return false
	end
	w:write(crypto.base64_encode(xorStream(key, mk))); w:close()
	local vf = io.open(keyFile, 'rb')
	local back = vf and vf:read('*a') or nil
	if vf then vf:close() end
	if not back or #back == 0 then
		logLine('warn', 'key file did not persist at ' .. keyFile .. ' - encryption disabled this session.')
		return false
	end
	dataKey = key
	return true
end

-- Verify AES actually round-trips before we trust it with real passwords.
local function cryptoSelfTest()
	if type(crypto) ~= 'table' or type(crypto.aes_encode) ~= 'function' or not dataKey then return false end
	local ok, res = pcall(function()
		local iv = crypto.aes_generate_iv()
		local msg = 'selftest\1\2\3-ABCxyz'
		return crypto.aes_decode(crypto.aes_encode(msg, dataKey, iv), dataKey, iv) == msg
	end)
	return ok and res == true
end

-- Encrypt/decrypt a single password field. Stored form: "AES1:<b64 iv>:<b64 ct>".
-- Falls back to plaintext passthrough if crypto isn't ready, so login never breaks.
local function encField(plain)
	if not cryptoReady or type(plain) ~= 'string' then return plain end
	local ok, out = pcall(function()
		local iv = crypto.aes_generate_iv()
		return 'AES1:' .. crypto.base64_encode(iv) .. ':' .. crypto.base64_encode(crypto.aes_encode(plain, dataKey, iv))
	end)
	return ok and out or plain
end

local function decField(stored)
	if type(stored) ~= 'string' then return stored end
	local ivB, ctB = stored:match('^AES1:(.-):(.*)$')
	if not ivB or not cryptoReady then return stored end -- plaintext / legacy, or crypto down
	local ok, pt = pcall(function()
		return crypto.aes_decode(crypto.base64_decode(ctB), dataKey, crypto.base64_decode(ivB))
	end)
	return ok and pt or stored
end

-- Apply fn to every password field (tAccData[k][5][j].text) in a base table.
local function mapPasswords(data, fn)
	if type(data) ~= 'table' then return data end
	for _, acc in pairs(data) do
		if type(acc) == 'table' and type(acc[5]) == 'table' then
			for _, entry in pairs(acc[5]) do
				if type(entry) == 'table' and type(entry.text) == 'string' then
					entry.text = fn(entry.text)
				end
			end
		end
	end
	return data
end

-- Load the base and decrypt passwords into memory (plaintext in RAM, as before).
local function loadBase(path)
	local data = loadJson(path)
	if not data then return false end
	return mapPasswords(deepCopy(data), decField)
end

-- Save the base with passwords encrypted (on a copy; in-memory data stays plain).
local function saveBase(data, path)
	return saveJson(mapPasswords(deepCopy(data), encField), path)
end

-- True if any password still looks encrypted after a load+decrypt, i.e. the
-- decrypt failed (wrong/lost key) - used to detect an unreadable base.
local function hasEncryptedRemnant(data)
	if type(data) ~= 'table' then return false end
	for _, acc in pairs(data) do
		if type(acc) == 'table' and type(acc[5]) == 'table' then
			for _, e in pairs(acc[5]) do
				if type(e) == 'table' and type(e.text) == 'string' and e.text:match('^AES1:') then return true end
			end
		end
	end
	return false
end

-- One-time move of the old plaintext config files into the secure AppData home.
-- (Directories are created by the caller before the key is set up.)
local function migrateStorage()
	-- settings: non-sensitive, plain move
	if not doesFileExist(settingsFile) and doesFileExist(oldSettingsFile) then
		local d = loadJson(oldSettingsFile)
		if d then saveJson(d, settingsFile); os.remove(oldSettingsFile) end
	end

	-- accounts: write the old plaintext base back at the new path, and only retire
	-- the plaintext original once the new copy loads AND decrypts cleanly.
	if not doesFileExist(accountsFile) and doesFileExist(oldAccountsFile) then
		local d = loadJson(oldAccountsFile)
		if type(d) == 'table' and saveBase(d, accountsFile) then
			local check = loadBase(accountsFile)
			if type(check) == 'table' and not hasEncryptedRemnant(check) then
				os.rename(oldAccountsFile, oldAccountsFile .. '.bak')
				logLine('info', 'Migrated saved accounts to AppData' .. (cryptoReady and ' and encrypted passwords.' or ' (encryption unavailable; stored as plaintext).'))
			else
				logLine('warn', 'migrated base failed its decrypt check; keeping original at ' .. oldAccountsFile)
			end
		end
	end
end

function main()
    if not isSampLoaded() or not isSampfuncsLoaded() then return end

    while not isSampAvailable() do wait(100) end

	--sampSetGamestate(0)
	
	-- Secure storage: create dirs FIRST (the key write needs keyDir to exist),
	-- set up the key, migrate any old plaintext base, then load.
	createDirectory(appDataDir)
	createDirectory(keyDir)
	local keyOk = loadOrCreateDataKey()
	cryptoReady = keyOk and cryptoSelfTest()
	if not cryptoReady then
		logLine('warn', 'encryption unavailable this session; passwords will be stored WITHOUT encryption.')
	end
	migrateStorage()

	if doesFileExist(settingsFile) then
		local data = loadJson(settingsFile)
		if data then
			tSetData = deepCopy(data)
		end
	else
		saveJson(tSetData, settingsFile)
	end

	if doesFileExist(accountsFile) then
		local data = loadBase(accountsFile)
		if type(data) == 'table' and not hasEncryptedRemnant(data) then
			tAccData = data
		else
			-- Encrypted base can't be decrypted with the current key (lost key, or a
			-- changed USER_SECRET / machine). Recover plaintext from the original/.bak,
			-- discard the mismatched key, generate a fresh one, and re-encrypt.
			local src = doesFileExist(oldAccountsFile) and oldAccountsFile or (oldAccountsFile .. '.bak')
			local plain = doesFileExist(src) and loadJson(src) or nil
			if type(plain) == 'table' then
				os.remove(keyFile)
				dataKey = nil
				cryptoReady = loadOrCreateDataKey() and cryptoSelfTest()
				tAccData = plain
				saveBase(tAccData, accountsFile)
				logLine('info', 'Re-keyed and recovered accounts from ' .. src .. '.')
			elseif type(data) == 'table' then
				tAccData = data -- unreadable and no backup; send-guard will warn per login
			end
		end
	else
		saveBase(tAccData, accountsFile)
	end

	sampRegisterChatCommand("accman", function(params)
		-- `/accman log [level|area]`: what autologin shows in chat (akacross.log).
		-- Before the menu check: logging works without the account manager.
		local logArgs = params and params:match('^%s*[Ll][Oo][Gg]%f[%A]%s*(.-)%s*$')
		if logArgs then
			if log then log.reply(logArgs, '/accman log')
			else sampAddChatMessage('[autologin] logging needs lib/akacross/log.lua.', 0xFFAA00) end
			return
		end
		if not menuAvailable then
			sampAddChatMessage('[autologin] the account manager needs lib/akacross '
				.. '(style, window, scale) - logins still work without it.', 0xFFAA00)
			return
		end
		window[0] = not window[0]
		if window[0] then
			pageId = 0
			editAcc = false
			selectAcc = -1
		end
	end)

	if tSetData.delay < 500 then
		tSetData.delay = 500
	end

	-- Keep the active account + session clock current while the game is alive,
	-- so onScriptTerminate can bank the session time without any SAMP calls.
	while true do
		wait(1000)
		updateAcc()
	end
end

function sampev.onSendClientJoin()
	currNick = ""
end

function getNick()
	if currNick ~= "" then
		return currNick
	end
	local result, id = sampGetPlayerIdByCharHandle(ped)
	if not result then 
		return -1
	end
	currNick = sampGetPlayerNickname(id)
	return currNick
end

function findAcc(nick, ip)
	for k, v in pairs(tAccData) do
		if nick == v[1] and ip == v[2] then
			return k
		end
	end
	return -1
end

function getAcc()
	local ip, port = sampGetCurrentServerAddress()
	if not ip or not port then return -1 end
	return findAcc(getNick(), ip .. ":" .. port)
end

function findDialog(id, dialog)
	for k, v in pairs(tAccData[id][5]) do
		if v.id == dialog then
			return k
		end
	end
	return -1
end

function hidePass(password)
	return tSetData.hidepass and string.gsub(password, ".", "*") or password
end

-- Refreshes the cached active account and rolls the session clock forward.
-- Safe to call while the game is alive (it queries SAMP via getAcc); must
-- NOT be called from onScriptTerminate - see the note there.
function updateAcc()
	local acc = getAcc()
	if acc > -1 and tAccData[acc] then
		local now = os.time()
		if activeAccIndex ~= acc then
			-- entered (or switched into) a known account: start its clock
			activeAccIndex = acc
			sessionTime = now
		end
		tAccData[acc][3] = os.date("%d.%m.%Y %H:%M:%S")
		tAccData[acc][4] = (tAccData[acc][4] or 0) + (now - sessionTime)
		sessionTime = now
	else
		-- not in a known account (menu / unknown server): stop timing
		activeAccIndex = -1
	end
end

function onScriptTerminate(scr, quitGame)
	if scr == script.this then
		-- Close the exit gate first: everything below can yield or fault,
		-- and the renderer must not still be drawing while it does.
		terminating = true
		-- Bank the final slice of the session using ONLY cached state. The old
		-- code called updateAcc() here, which queries SAMP (sampGetCurrentServerAddress
		-- / sampGetPlayerNickname); on quit samp.dll is already tearing down, so
		-- those reads hit freed memory and crashed (ACCESS_VIOLATION). Never touch
		-- SAMP in a terminate handler.
		if activeAccIndex > -1 and sessionTime > 0 and tAccData[activeAccIndex] then
			tAccData[activeAccIndex][3] = os.date("%d.%m.%Y %H:%M:%S")
			tAccData[activeAccIndex][4] = (tAccData[activeAccIndex][4] or 0) + (os.time() - sessionTime)
		end
		saveJson(tSetData, settingsFile)
		saveBase(tAccData, accountsFile)
	end
end

function sampev.onShowDialog(dialogid, style, title, button1, button2, text)
	if style == 1 or style == 3 and dialogid ~= 5 then -- 5 is change password dialog
		local acc = getAcc()
		local bool = false
		if acc > -1 then
			local dialog = findDialog(acc, dialogid)
			if dialog > -1 then
				lua_thread.create(function() -- Zhao made me add a delay ages ago because you can login way too fast
					wait(tSetData.delay)
					local pw = tAccData[acc][5][dialog].text
					if type(pw) == 'string' and pw:find('^AES1:') then
						-- decryption failed (key/base mismatch): never send ciphertext to the server
						sampAddChatMessage('[autologin] Could not decrypt the saved password (key/base mismatch). Not sending it - re-save the password, or restore config\\account.base.bak.', 0xFF4747)
						return
					end
					sampSendDialogResponse(dialogid, 1, 0, tostring(pw))
				end)
				return false
			else
				bool = true
			end
		else
			bool = true
		end
		if bool then
			dialogData.check = true
			dialogData.id = dialogid
			dialogData.title = title
		end
	else
		dialogData.check = false
		dialogData.id = -1
		dialogData.title = ""
	end
end

function sampev.onSendDialogResponse(dialogid, button, list, text)
	if dialogData.check and dialogData.id == dialogid and button == 1 then
		local ip, port = sampGetCurrentServerAddress()
		table.insert(dialogResponses, {
			id = dialogid,
			title = dialogData.title,
			text = text,
			time = os.date("%H:%M:%S"),
			ip = ip .. ":" .. port,
			nick = getNick()
		})
		dialogData.check = false
		dialogData.id = -1
		dialogData.title = ""
	end
end

--[[
    Escape closes the focused window, and akacross.window arbitrates that across
    every script using it - which is why this delegates instead of repeating the
    rule. The hand-rolled version here swallowed the press and closed on the
    release, which is the same rule, but only ever knew about THIS window.
]]
function onWindowMessage(msg, wparam, lparam)
	if windowM then windowM.escapeKey(msg, wparam, lparam) end
end

imgui.OnInitialize(function()
    imgui.GetIO().IniFilename = nil
	-- apply() writes the LIVE style, so it has to run on the render thread.
	-- Per Lua state: this restyles only what autologin draws.
	if styleM then styleM.apply(ACCENT, ACCENT_DIM) end
end)


--[[
    THE MENU BAR IS A TAB BAR NOW, and it had to become one.

    ImGui positions a MenuBar itself, immediately under the title bar - or at
    the very top of the window when NoTitleBar is set. The registry's bar is
    NoTitleBar plus a strip painted on the draw list at those same coordinates,
    so the two would occupy one rectangle: our fill over ImGui's menu-bar
    background, its menu items drawn on top of our fill. There is no ordering
    that makes those coexist.

    A tab bar is a normal widget in the content area, so it sits below the
    drawn bar with no argument about who owns the top of the window - and it is
    what the other nine menus in this folder already use for exactly this job.

    The BODIES ARE UNTOUCHED. This bar only moves `pageId`; the `if pageId == 0
    ... elseif` chain below still draws the page, in the same order, with the
    same locals. That is deliberate - the three pages hold account data and a
    password field, and restructuring them is not what "move it onto the
    registry" should mean.
]]
local PAGES = {
	{id = 0, label = 'Accounts'},
	{id = 1, label = 'Save'},
	{id = 2, label = 'Settings'},
}

--[[
    ImGuiTabItemFlags_SetSelected, so /accman can still land on Accounts.

    The command resets pageId to 0, which under the MenuBar WAS the selection.
    A tab bar owns its own selection instead, so an outside write becomes a
    REQUEST honoured for one frame. Read off the enum where this mimgui exposes
    it, with the literal as the fallback: a wrong value here would silently pin
    the window to one page. Same shape autobind's settings tabs use.
]]
local TAB_SET_SELECTED = 2
do
	local ok, lib = pcall(function() return require('akacross.mimgui').lib end)
	if ok and lib then
		local okFlag, value = pcall(function() return lib.ImGuiTabItemFlags_SetSelected end)
		if okFlag and type(value) == 'number' then TAB_SET_SELECTED = value end
	end
end

local pendingPage, lastDrawnPage = nil, nil

--[[
    THE PAGE LAYOUT, IN SCALED PIXELS.

    Every number below used to sit inline as a bare literal: the column widths,
    the detail panel's corner and size, the button width, the empty-list chip.
    The WINDOW has always been scaled - the registry's sizer is scaleM.i(700) by
    scaleM.i(500) - so above 1080p the frame grew and its contents did not. The
    detail panel is the visible half of that: pinned at (451, 44) with a size of
    247x448, it is exactly the right-hand column of a 700x500 window and a small
    box adrift in the top-left corner of anything larger.

    Built once and rebuilt on a scale change rather than computed per frame,
    which also stops the eight identical ImVec2(215, 0) button sizes from being
    eight fresh allocations on every frame the window is open.

    Guarded on scaleM because this function is defined at file scope: drawAccman
    is only ever CALLED from inside the menuAvailable block below, but a
    stripped install still has to LOAD this file.
]]
local L = {}
local function buildLayout()
	local f, i = scaleM.f, scaleM.i
	L.accCols    = {i(180), i(180), i(200), i(100)}
	L.saveCols   = {i(160), i(150), i(150), i(150), i(150)}
	L.setCols    = {i(500), i(150)}
	L.detailCols = {i(90), i(150)}
	L.detailPos  = imgui.ImVec2(i(451), i(44))
	L.detailSize = imgui.ImVec2(i(247), i(448))
	L.emptySize  = imgui.ImVec2(i(110), i(20))
	L.emptyPad   = imgui.ImVec2(f(4), f(2))
	L.emptyRound = f(10)
	L.emptyDx, L.emptyDy = f(55), f(10)
	L.btn        = imgui.ImVec2(i(215), 0)
	L.popupBtn   = imgui.ImVec2(i(150), 0)
	L.itemW      = f(215)
	-- reused every frame the empty chip is drawn; the position depends on the
	-- live window size, so it is the one thing here that cannot be baked
	L.emptyPos   = L.emptyPos or imgui.ImVec2(0, 0)
end
if scaleM then
	buildLayout()
	scaleM.onRebuild(buildLayout)
end

local function drawAccman()
	-- Someone wrote pageId behind the tab bar's back (/accman); honour it once.
	if pendingPage == nil and pageId ~= lastDrawnPage then
		pendingPage = pageId
	end

	if imgui.BeginTabBar('##alTabs') then
		for i = 1, #PAGES do
			local page = PAGES[i]
			local flags = (pendingPage == page.id) and TAB_SET_SELECTED or 0
			if imgui.BeginTabItem(page.label, nil, flags) then
				if pageId ~= page.id then
					pageId = page.id
					selectAcc = -1
				end
				lastDrawnPage = page.id
				imgui.EndTabItem()
			end
		end
		imgui.EndTabBar()
	end
	pendingPage = nil

	local count = 0
	if pageId == 0 then
		local acc = getAcc()
		imgui.Columns(4, nil, false)
		imgui.SetColumnWidth(-1, L.accCols[1]); imgui.Text(u8"Nickname"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, L.accCols[2]); imgui.Text(u8"Server"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, L.accCols[3]); imgui.Text(u8"Last activity"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, L.accCols[4]); imgui.Text(u8"Online"); imgui.NextColumn()
		for k, v in pairs(tAccData) do
			local push = false
			count = count + 1
			if acc > -1 and acc == k and k ~= selectAcc then
				imgui.PushStyleColor(imgui.Col.Header, ROW_ACTIVE)
				push = true
			end
			if imgui.Selectable(tostring(v[1]) .. "##" .. k, k == selectAcc or push, imgui.SelectableFlags.SpanAllColumns) then
				selectAcc = k
				editAcc = false
			end
			if push then
				imgui.PopStyleColor()
				push = false
			end
			imgui.NextColumn()
			-- igText is printf and these are account data, so they go in as an
			-- ARGUMENT: a nickname or a server address containing a '%' is
			-- otherwise read as a format specifier.
			imgui.Text("%s", tostring(v[2]))
			imgui.NextColumn()
			imgui.Text("%s", tostring(v[3]))
			imgui.NextColumn()
			imgui.Text("%s", tostring(math.floor(v[4] / 3600)) .. u8" h.")
			imgui.NextColumn()
		end

		if imgui.Button("+") then
			table.insert(tAccData, {
				"Nickname",
				"0.0.0.0",
				os.date("%d.%m.%Y %H:%M:%S"),
				0,
				{
					{id = 0, text = ""}
				}
			})
		end

		imgui.Columns(1)
	elseif pageId == 1 then
		imgui.Columns(5, nil, false)
		imgui.SetColumnWidth(-1, L.saveCols[1]); imgui.Text(u8"Dialogue[ID]"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, L.saveCols[2]); imgui.Text(u8"Nickname"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, L.saveCols[3]); imgui.Text(u8"Server"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, L.saveCols[4]); imgui.Text(u8"Entry"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, L.saveCols[5]); imgui.Text(u8"Time"); imgui.NextColumn()
		for k, v in pairs(dialogResponses) do
			count = count + 1
			if imgui.Selectable(tostring(u8(string.gsub(v.title, "%{.*%}", "") .. "[" .. v.id .. "]")) .. "##" .. k, k == selectAcc, imgui.SelectableFlags.SpanAllColumns) then
				selectAcc = k
			end
			imgui.NextColumn()
			imgui.Text("%s", tostring(v.nick))
			imgui.NextColumn()
			imgui.Text("%s", tostring(v.ip))
			imgui.NextColumn()
			-- the captured dialog entry: a password, or whatever the player typed.
			-- The single most likely string in this window to carry a '%'.
			imgui.Text("%s", tostring(u8(v.text:len() > 20 and string.sub(hidePass(v.text), 1, 20) .. " .." or hidePass(v.text))))
			imgui.NextColumn()
			imgui.Text("%s", tostring(v.time))
			imgui.NextColumn()
		end
		imgui.Columns(1)
	elseif pageId == 2 then
		imgui.Columns(2, nil, false)
		imgui.SetColumnWidth(-1, L.setCols[1]); imgui.Text(u8"Parameter"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, L.setCols[2]); imgui.Text(u8"Status"); imgui.NextColumn()

		if imgui.Selectable(tostring(u8("Hide passwords")), false, imgui.SelectableFlags.SpanAllColumns) then
			tSetData.hidepass = not tSetData.hidepass 
			saveJson(tSetData, settingsFile)
		end
		imgui.NextColumn()
		imgui.Text(u8(tSetData.hidepass and "On" or "Off")); imgui.NextColumn()

		imgui.Text(u8"Login Delay"); imgui.NextColumn()
		imgui.PushItemWidth(-1)
		local step = 50
		local min = 500
		local max = 5000
		
		-- Snap before showing the slider
		loginDelay[0] = math.floor((loginDelay[0] + step/2) / step) * step
		if loginDelay[0] < min then loginDelay[0] = min end
		if loginDelay[0] > max then loginDelay[0] = max end
		
		if imgui.SliderInt("##login_delay", loginDelay, min, max, "%d ms") then
			-- No need to snap again, already snapped above
			tSetData.delay = loginDelay[0]
			saveJson(tSetData, settingsFile)
		end
		imgui.PopItemWidth()
		imgui.NextColumn()

		imgui.Columns(1)
	end
	if count == 0 and pageId < 2 then
		local size = imgui.GetWindowSize()
		L.emptyPos.x, L.emptyPos.y = size.x / 2 - L.emptyDx, size.y / 2 + L.emptyDy
		imgui.SetCursorPos(L.emptyPos)
		imgui.PushStyleColor(imgui.Col.ChildBg, CHIP_BG)
		imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, L.emptyPad)
		imgui.PushStyleVarFloat(imgui.StyleVar.ChildRounding, L.emptyRound)
		imgui.BeginChild("##bgEmpty", L.emptySize, false, imgui.WindowFlags.AlwaysUseWindowPadding)
		imgui.Text(u8'  List is empty ...')
		imgui.EndChild()
		imgui.PopStyleVar(2)
		imgui.PopStyleColor()
	end
	if selectAcc > -1 then
		imgui.SetCursorPos(L.detailPos)
		imgui.PushStyleColor(imgui.Col.ChildBg, PANEL_BG)
		imgui.BeginChild("##bgTwo", L.detailSize, false, imgui.WindowFlags.AlwaysUseWindowPadding)
		if pageId == 0 then
			local data = tAccData[selectAcc]
			imgui.Text("%s", u8(data[1]))
			imgui.Separator()
			imgui.Text("%s", u8("Server: " .. data[2]))
			imgui.Text("%s", u8("Activity: " .. data[3]))
			imgui.Text("%s", u8("Total online: " .. math.floor(data[4] / 3600) .. " h."))
			imgui.PushStyleColor(imgui.Col.ChildBg, NO_BG)
			imgui.Columns(2, nil, false)
			imgui.Separator()
			imgui.SetColumnWidth(-1, L.detailCols[1]); imgui.Text(u8("Dialogue:")); imgui.NextColumn()
			imgui.SetColumnWidth(-1, L.detailCols[2]); imgui.Text(u8("Password:")); imgui.NextColumn()
			imgui.Columns(1)
			imgui.Columns(2, nil, false)
			imgui.SetColumnWidth(-1, L.detailCols[1]); imgui.NextColumn()
			imgui.SetColumnWidth(-1, L.detailCols[2]); imgui.NextColumn()
			local pData = data[5]
			if pData then
				for k, v in pairs(pData) do
					if type(v) == "table" and v.id and v.text then
						imgui.Selectable(tostring(v.id), false, imgui.SelectableFlags.SpanAllColumns)
						if imgui.BeginPopupContextItem() then
							if imgui.Button(u8("Copy password"), L.popupBtn) then
								if type(v.text) == 'string' and v.text:find('^AES1:') then
									sampAddChatMessage('[autologin] That password could not be decrypted; nothing copied.', 0xFF4747)
								else
									setClipboardText(v.text)
								end
								imgui.CloseCurrentPopup()
							end
							if imgui.Button(u8("To remove the password"), L.popupBtn) then
								table.remove(tAccData[selectAcc][5], k)
								imgui.CloseCurrentPopup()
								saveBase(tAccData, accountsFile)
							end
							imgui.EndPopup()
						end
						imgui.NextColumn()
						imgui.Text("%s", tostring(hidePass(v.text)))
						imgui.NextColumn()
					end
				end
			end
			imgui.Separator()
			imgui.Columns(1)
			imgui.PopStyleColor()
			if editAcc then
				imgui.PushItemWidth(L.itemW)
				imgui.InputText("##nick", editData.nick, sizeof(editData.nick))
				imgui.InputText("##server", editData.server, sizeof(editData.server))
				imgui.PopItemWidth()

				if imgui.Button(u8("Save"), L.btn) then
					tAccData[selectAcc][1] = u8(str(editData.nick))
					tAccData[selectAcc][2] = u8(str(editData.server))
					editAcc = false
					saveBase(tAccData, accountsFile)
				end
				if imgui.Button(u8("Cancel"), L.btn) then
					editAcc = false
				end
				imgui.Separator()
			end
			if imgui.Button(u8("Connect"), L.btn) then
				updateAcc()
				local ip, port = string.match(data[2], "(.+)%:(%d+)")
				sampConnectToServer(ip, tonumber(port))
				sampSetLocalPlayerName(data[1])
				currNick = data[1]
			end
			if imgui.Button(u8("Change data"), L.btn) then
				editAcc = not editAcc
				setBuffer(editData.nick, editAcc and data[1] or "")
				setBuffer(editData.server, editAcc and data[2] or "")
			end
			if imgui.Button(u8("Delete all data"), L.btn) then
				table.remove(tAccData, selectAcc)
				selectAcc = -1
				saveBase(tAccData, accountsFile)
			end
			if imgui.Button(u8("Exit"), L.btn) then 
				selectAcc = -1 
			end
		elseif pageId == 1 then
			local data = dialogResponses[selectAcc]
			-- "\the database" was a \t escape that had swallowed the capital T of
			-- "The": the line rendered as a tab followed by "he database".
			local text = u8("You are going to save the password for your account " .. data.nick .. " on the server " .. data.ip .. ".\n\nBy selecting save you agree to the unencrypted storage of your personal data.\n\nThe database is stored strictly on your PC, but is not protected from interference of other plug-ins/scripts/programs.\n\nYou confirm save?")
			-- printf, and the text carries a nickname and a server address
			imgui.TextWrapped("%s", text)
			if imgui.Button(u8("Save password"), L.btn) then
				local id = findAcc(data.nick, data.ip)
				if data.id == 5 then
					-- Change password: replace or add dialog with id 2
					if id > -1 then
						local replaced = false
						for _, entry in ipairs(tAccData[id][5]) do
							if entry.id == 2 then
								entry.text = data.text
								replaced = true
								break
							end
						end
						if not replaced then
							table.insert(tAccData[id][5], {id = 2, text = data.text})
						end
					end
				else
					if id > -1 then
						local dId = findDialog(id, data.id)
						if dId == -1 then 
							table.insert(tAccData[id][5], {id = data.id, text = data.text}) 
						end
					else
						table.insert(tAccData, {
							data.nick,
							data.ip,
							os.date("%d.%m.%Y %H:%M:%S"),
							0,
							{
								{ id = data.id, text = data.text }
							}
						})
					end
				end
				selectAcc = -1
				saveBase(tAccData, accountsFile)
			end
			if imgui.Button(u8("Exit##2"), L.btn) then 
				selectAcc = -1 
			end
		end
		imgui.EndChild()
		imgui.PopStyleColor()
	end
end

--[[
    The window, on akacross.window.

    What this replaces, inline in the old subscription: a per-frame recompute of
    the screen centre, SetNextWindowPos, SetNextWindowSize, a Begin/End pair
    with no guard around the body, and (below) a hand-rolled Escape handler that
    reimplemented the swallow-the-press/close-on-the-release rule the registry
    already arbitrates across every script using it.

    `accmanFrame` keeps its name: akacross.cursor attaches to it further down,
    and mimgui folds HideCursor across every rendering subscription, so the
    subscription this script draws from has to be the one the cursor manager
    knows about.
]]
local accmanFrame
local windows

if menuAvailable then
	local screenRes = imgui.ImVec2(0, 0)
	local mousePos  = imgui.ImVec2(0, 0)
	-- Centred at load, which is what SetNextWindowPos(centre, FirstUseEver)
	-- did. The registry drags this vector from here; nothing persists it, so
	-- the window re-centres each session exactly as it used to.
	local sw, sh = getScreenResolution()
	local windowPos = imgui.ImVec2(sw / 2, sh / 2)

	windows = windowM.new{
		screenRes = screenRes,
		mousePos = mousePos,
		-- the registry's own bar with the fill passed in; without this it
		-- defaults to the active accent and paints a solid cyan strip
		onTitleBar = function(name, title)
			local e = windows and windows:get(name)
			if not e then return end
			local h = e.titlebarHeight and e.titlebarHeight[0]
			styleM.titleBar{
				title = title,
				color = TITLEBAR_FILL,
				scaledHeight = (h and h > 0) and h or nil,
				onClose = function() e.open[0] = false end,
			}
		end,
	}

	windows:add(u8('Autologin'), {
		open = window,
		pos = windowPos,
		pivot = imgui.ImVec2(0.5, 0.5),
		size = imgui.ImVec2(WINDOW_W, WINDOW_H),
		-- MenuBar is gone with the menu bar itself; NoTitleBar is what adopts
		-- the registry's drawn strip
		flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse
			+ imgui.WindowFlags.NoSavedSettings + imgui.WindowFlags.NoTitleBar,
		borderSize = new.float(1),
		dragging = new.bool(true),
		titlebarHeight = new.int(30),
		overlay = new.bool(false),
		role = windowM.ROLE_WINDOW,
		allowCursor = new.bool(true),
		sizer = function(size)
			size.x = scaleM.i(WINDOW_W)
			size.y = scaleM.i(WINDOW_H)
			scaleM.clampToScreen(size, 0.92)
		end,
		-- Guarded: this body touches the account base and a password buffer, and
		-- an error mid-draw must not skip the End the registry pairs for us.
		draw = function()
			local ok, err = pcall(drawAccman)
			if not ok then logLine('error', 'accman draw error: ' .. tostring(err)) end
		end,
	})

	windows:buildSizes()
	scaleM.onRebuild(function() windows:buildSizes() end)

	accmanFrame = imgui.OnFrame(function() return not terminating end, function()
		local res = imgui.GetIO().DisplaySize
		screenRes.x, screenRes.y = res.x, res.y
		mousePos.x, mousePos.y = getCursorPos()
		if notification then notification.RenderNotifications() end
		windows:render()
		if notification then notification.RenderModalNotifications() end
	end)
else
	logLine('warn', 'lib/akacross is incomplete - the account manager is '
		.. 'unavailable; logins still work. /accman will say so.')
end

-- ---------------------------------------------------------------------------
-- Cursor / input ownership (akacross.cursor)
-- ---------------------------------------------------------------------------
-- The account manager is meant to be usable at the login screen, so the two
-- guards that assume an in-game player (`spawned`, `playing`) are relaxed. The
-- rest stay on: nothing of ours is active over chat input, the pause menu, or
-- while the game is alt-tabbed, and our cursor steps aside (window still
-- clickable) whenever a SA-MP dialog, SA-MP's own cursor or the SAMPFUNCS
-- console already owns a pointer.
--
-- This is what keeps autologin and autobind from fighting: neither script pokes
-- showCursor directly, both let mimgui actuate, and mimgui only ever releases
-- what its own Lua state took.
-- Both arms are guarded on accmanFrame: with lib/akacross incomplete there is
-- no menu, so there is no rendering subscription to hand either of them.
if cursorM and accmanFrame then
	cursorM.setup({
		guards = { spawned = false, playing = false },
		log = log and log.scope('cursor').line or print
	})
	cursorM.attach(accmanFrame)
	if notification then notification.AttachCursor(cursorM, 'autologin') end
	cursorM.register('autologin:accman', {
		condition = function() return window[0] end,
		cursor = true,
		input  = true,
		lock   = false
	})
elseif accmanFrame then
	accmanFrame.HideCursor = false -- pre-module behaviour
end

function isTableEmpty(t)
    return type(t) == "table" and next(t) == nil
end

function saveJson(data, path)
    if not data or not path or isTableEmpty(data) then
		return false 
	end
    local file = io.open(path, "w")
    if file then
        file:write(encodeJson(data))
        file:close()
        return true
    end
    return false
end

function loadJson(path)
	if not path then return false end
	local file = io.open(path, "r")
	if file then
		local content = file:read("*all")
		file:close()
		return decodeJson(content)
	end
	return false
end

function deepCopy(original)
    local copy = {}
    for k, v in pairs(original) do
        if type(v) == "table" then
            copy[k] = deepCopy(v)
        else
            copy[k] = v
        end
    end
    return copy
end
