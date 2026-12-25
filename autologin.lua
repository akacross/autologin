-- SPDX-License-Identifier: GPL-3.0-or-later
script_name("autologin")
script_description("Remembers your SA-MP login dialogs and answers them; passwords are stored encrypted (AES-256).")
script_version("0.3.13")
script_authors("akacross")
script_url("https://github.com/akacross/autologin")

-- Profiler first (akacross.perf): it has to see every wait() and event handler
-- this script registers. Inert until /perf turns it on for every mod at once.
do local ok, perf = pcall(require, 'akacross.perf'); if ok then perf.setup{env = getfenv(1)} end end

local thisScriptRef = thisScript()
local scriptName    = thisScriptRef.name
local scriptVersion = thisScriptRef.version
local shortName     = "al"
local MOD_ID        = 'autologin'
local REPO_URL      = 'https://updates.akacross.com/akacross/autologin'
local RELEASE_REF   = 'v' .. scriptVersion

-- Exit gate: set in onScriptTerminate so the OnFrame draw callback stops before
-- the D3D teardown (docs/CRASH_ANALYSIS.md step 0).
local terminating = false

-- SAMP-API layer (BOOT-6). SAMPFUNCS.asi + CLEO.asi provide the SA-MP Lua API
-- and are required: main() stops without them. RakLua + SF.lua (+ sampapi) is
-- a buggy, unmaintained stand-in for that pair; it is loaded when SAMPFUNCS is
-- absent only so the libraries that name the API resolve. Never downloaded.
if not isSampfuncsLoaded() then
    local ok, err = pcall(function()
        require('RakLua').defineSampLuaCompatibility()
        pcall(require, 'sflua')
    end)
    if not ok then
        print(("[%s] SAMP compatibility libraries (RakLua/SF.lua) are missing or broken: %s"):format(scriptName, tostring(err)))  -- print: before any library loads
        print(("[%s] Run with SAMPFUNCS.asi + CLEO.asi. Script cannot continue."):format(scriptName))  -- print: before any library loads
        return
    end
end


-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
-- Logins first: the required rows are what answering the login dialog needs,
-- plus the logger and the config set. The account manager's UI is one
-- all-or-nothing group of required = false rows, so a missing file costs the
-- manager, never the logins. Without crypto_lua passwords stay plaintext.
local DEPENDENCIES = {
    {name = 'moonloader',             var = 'moonloader'},
    {name = 'ffi',                    var = 'ffi'},
    {name = 'akacross.mimgui',        var = 'imgui'},
    {name = 'encoding',               var = 'encoding'},
    {name = 'lib.samp.events',        var = 'sampev'},
    {name = 'bit',                    var = 'bit'},
    {name = 'crypto_lua',             var = 'crypto', required = false},
    {name = 'akacross.log',           var = 'logM'},
    {name = 'akacross.commands',      var = 'cmdM'},   -- chat commands, handed back on terminate
    {name = 'autologin.accounts',  var = 'accountsM'},   -- the base format and rules (host-tested)
    {name = 'akacross.config',        var = 'configM'},
    {name = 'akacross.scale',         var = 'scaleM', required = false},
    {name = 'akacross.style',         var = 'styleM', required = false},
    {name = 'akacross.window',        var = 'windowM', required = false},
    {name = 'akacross.cursor',        var = 'cursorM', required = false},
    {name = 'akacross.notifications', var = 'notification', required = false},
    {name = 'akacross.font_atlas',    var = 'fontAtlasM', required = false},
    {name = 'akacross.interface',     var = 'interfaceM', required = false},
    {name = 'akacross.app',           var = 'appM', required = false},
    {name = 'akacross.updater',       var = 'updaterM'},   -- the release flow (UI-free)
    {name = 'akacross.update_ui',     var = 'updateUiM', required = false},   -- its banner, section and window
    {name = 'akacross.hotkeys',       var = 'hotkeysM'},   -- the bind set (UI-free; editor: akacross.keybinds)
}

-- ---------------------------------------------------------------------------
-- Bootstrap (BOOT-2/3): the same bytes in every mod - only the identity locals
-- (MOD_ID, REPO_URL, RELEASE_REF) and DEPENDENCIES above it differ. All it can
-- leave to the shared runtime is deps.boot (sync this release's manifest,
-- repair, load); what stays here fetches lib/akacross/deps.lua itself when it
-- is missing or too old to boot. Natives only: it repairs what it would import.
-- lib/akacross/test/entry_check.lua fails any entry whose copy has drifted.
-- ---------------------------------------------------------------------------
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then return false end
    local wd = getWorkingDirectory()
    local path = wd .. '\\lib\\akacross\\deps.lua'
    local f = io.open(path, 'rb')
    local text = f and f:read('*a') or ''
    if f then f:close() end
    if text:find('function deps.boot', 1, true) then return false end

    -- this release's manifest, for THIS version only: it names deps.lua's URL
    -- (the shared runtime's tag the release was built with)
    local function manifestAt(file)
        local h = io.open(file, 'rb')
        local chunk = h and loadstring(h:read('*a') or '')
        if h then h:close() end
        if not chunk then return nil end
        local ok, m = pcall(setfenv(chunk, {}))
        return ok and type(m) == 'table' and m.version == scriptVersion and type(m.files) == 'table' and m or nil
    end
    -- download, prove it, install, reload
    local function fetch(url, target, proven)
        local staging = target .. '.new'
        createDirectory(target:match('^(.*)\\'))
        os.remove(staging)
        downloadUrlToFile(url, staging, function(_, status)
            if status ~= 6 then return end
            lua_thread.create(function()
                wait(750)   -- status 6 fires before the handle closes
                if not proven(staging) then os.remove(staging) return end
                os.remove(target)
                if not os.rename(staging, target) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(target, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end)
    end

    local say = '[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing')
    local manifestPath = wd .. '\\lib\\' .. MOD_ID .. '\\manifest.lua'
    local m = manifestAt(manifestPath)
    if not m then
        print(say .. " - fetching this release's manifest to find it")
        fetch(REPO_URL .. '/-/raw/' .. RELEASE_REF .. '/lib/' .. MOD_ID .. '/manifest.lua', manifestPath, manifestAt)
        return true
    end
    local spec = m.files['akacross/deps.lua']
    local url = type(spec) == 'table' and type(spec.url) == 'string' and spec.url:find('^https://') and spec.url
    if not url then return false end
    if #text > 0 then
        -- an old copy is replaced at most once per version: a tag still
        -- serving it must not be refetched every launch
        local marker = wd .. '\\config\\' .. MOD_ID .. '\\.depsboot'
        local mf = io.open(marker, 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(wd .. '\\config\\' .. MOD_ID)
        mf = io.open(marker, 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end
    print(say .. ' - fetching it, then repairing the rest')
    fetch(url, path, function(file) return loadfile(file) ~= nil end)
    return true
end
-- 64-bit (ReSAMP's MoonLoader): the releases it would fetch are 32-bit, and deps.lua is
-- installed in lib64. bootstrapDeps itself stays the shared copy (entry_check).
if not (jit and jit.arch == 'x64') and bootstrapDeps() then
    function main() wait(-1) end
    return
end

-- deps.boot: sync against this release's manifest (fetched once when absent),
-- repair what is missing, then load DEPENDENCIES in order. `repairing` means a
-- download is under way and the script reloads when it lands, so this
-- instance parks; a failed load has printed what is missing and installed a
-- main() that repeats it in chat - a module cannot end the chunk that called it.
local okDeps, deps = pcall(require, 'akacross.deps')
if not (okDeps and type(deps) == 'table' and deps.boot) then
    print('[' .. shortName:upper() .. '] cannot start - lib/akacross/deps.lua is unavailable')
    return
end
local modules, depReport, repairing = deps.boot{
    mod = MOD_ID, repo = REPO_URL, ref = RELEASE_REF, version = scriptVersion,
    label = shortName:upper(), script = thisScriptRef, dependencies = DEPENDENCIES,
}
if repairing then
    function main() wait(-1) end
    return
end
if not depReport.ok then return end

local ffi          = modules.ffi
local imgui        = modules.imgui
local encoding     = modules.encoding
local sampev       = modules.sampev
local bit          = modules.bit
local crypto       = modules.crypto
local logM         = modules.logM
local cmdM = modules.cmdM
local accountsM = modules.accountsM
local configM      = modules.configM
local cursorM      = modules.cursorM
local styleM       = modules.styleM
local windowM      = modules.windowM
local scaleM       = modules.scaleM
local notification = modules.notification
local fontAtlasM   = modules.fontAtlasM
local interfaceM   = modules.interfaceM
local appM         = modules.appM
local updaterM   = modules.updaterM
local updateUiM  = modules.updateUiM
local hotkeysM     = modules.hotkeysM
-- The manager is one group (adoption_rules.optional_ui_group): half a UI stack
-- is worse than none, and the logins never need it.
local menuAvailable = (scaleM and styleM and windowM and cursorM and notification
	and fontAtlasM and interfaceM and appM and updateUiM) and true or false

encoding.default = 'CP1251'
local u8 = encoding.UTF8
-- The account manager converts its fixed labels every frame while open.
local u8m do
	local ok, memo = pcall(require, 'akacross.u8memo')
	u8m = ok and type(memo) == 'table' and memo.wrap(u8) or u8
end

local workingDir = getWorkingDirectory()

-- Old plaintext locations (game config folder) - used only for one-time migration.
local oldConfigPath   = workingDir .. '\\config\\'
local oldSettingsFile = oldConfigPath .. 'autologin.json'
local oldAccountsFile = oldConfigPath .. 'account.base'

-- Accounts and settings live in Roaming AppData; the AES key in Local AppData,
-- apart from the base, so a leaked base can't be decrypted without it.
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
local SCRIPT_SECRET = 'autologin::akacross::v1' -- versioning salt; leave as-is
-- >>> PERSONALIZE THIS <<< It is mixed into your encryption key, so even someone
-- who copies your account.base + key files cannot decrypt them without also
-- knowing this value. Change it to anything unique and keep it private.
-- (Changing it later re-locks existing data; autologin will re-key from your
-- config\account.base.bak automatically, or you re-enter passwords once.)
local USER_SECRET   = 'YOURMOMNIGGA2272'
local dataKey       = nil   -- raw AES key, in memory only
local cryptoReady   = false -- set true by the self-test once AES round-trips

-- akacross.log: warnings to moonloader.log, info and up to logs\akacross.log.
local log = logM.setup{name = scriptName}
local function logLine(level, message) log[level]('%s', message) end

-- The accent pair: ACCENT marks what is live, ACCENT_DIM fills the large areas
-- (tabs, headers, hovers, borders, selection).
local ACCENT = {0x3A / 255, 0xCF / 255, 0xDE / 255}
local ACCENT_DIM = {0x1C / 255, 0x6E / 255, 0x78 / 255}      -- the resting fill, #1C6E78

-- Panel colours derived from the accents, so they follow them; the detail
-- panel is the title bar's #1A2029, slightly translucent, so the two read as
-- one surface.
local ROW_ACTIVE = imgui.ImVec4(ACCENT[1], ACCENT[2], ACCENT[3], 0.22)
local CHIP_BG    = imgui.ImVec4(ACCENT_DIM[1], ACCENT_DIM[2], ACCENT_DIM[3], 0.35)
local PANEL_BG   = imgui.ImVec4(0x1A / 255, 0x20 / 255, 0x29 / 255, 0.95)
local NO_BG      = imgui.ImVec4(0, 0, 0, 0)

-- Design size; the registry's sizer scales it and clamps it to the screen.
local WINDOW_W, WINDOW_H = 700, 500

local new, str, sizeof = imgui.new, ffi.string, ffi.sizeof

-- A Lua string into a fixed char buffer: zeroed, then at most size - 1 bytes,
-- NUL-terminated (ffi.copy with a string source reads `count` bytes from it).
-- Mirrors akacross.functions' setBuffer so autologin loads without lib/akacross.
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

-- uiScale is the Interface tab's menu scale: a float[1] the app and the tab
-- hold, which cjc loads into in place
local tSetData = {hidepass = true, delay = 500, uiScale = new.float[1](1.0)}

-- The settings are a config set in autologin's AppData folder, beside the
-- account base (which is not part of the set: saveBase encrypts a copy). The
-- delay is clamped to the slider's range.
-- The release (akacross.updater): check, offer, /accman update, the update
-- window and notice. State in config/autologin/update.json.

local release = updaterM.release{
    label = 'Autologin', mod = MOD_ID, repo = REPO_URL, version = scriptVersion,
    scriptPath = thisScriptRef.path, command = '/accman', log = log,
    say = function(t) sampAddChatMessage('[autologin] ' .. t, 0xFFAA00) end,
    toast = function(text, kind) if notification then notification.Notification(scriptName, text, kind or 'info', 8.0) end end,
    reload = function() thisScriptRef:reload() end,
}

local cfg = configM.open(MOD_ID, {dir = appDataDir})
cfg:register('settings', tSetData, {schema = {version = 1, ranges = {delay = {500, 5000}, uiScale = {0.5, 2.0}}}})
-- The binds: the Menu key only, which the bind set (below) adds, unbound.
local Keybinds = {}
cfg:register('keybinds', Keybinds, {clear = hotkeysM.clearSaved, schema = {version = 1}})
cfg:autosave{quiet = 2000}
-- akacross.app, made with the window further down; main() and the Interface
-- tab reach it through this forward declaration.
local app
local tAccData = {}
local window = new.bool(false)
local pageId = 0
local selectAcc = -1
local sessionTime = 0
local activeAccIndex = -1
local currNick = ""
-- This connection's answered login dialogs (accounts.nextAnswer); a new table on join.
local loginSession = {}
local loginDelay = new.int(500)
local dialogData = {check = false, id = -1, title = ''}
local dialogResponses = {}
local editAcc = false
local editData = {
	nick = new.char[128]("Nickname"),
	server = new.char[128]("IP:Port")
}

-- /accman and the Menu key: open on Accounts, or say why there is no manager.
local function toggleManager()
	if not menuAvailable then
		sampAddChatMessage('[autologin] the account manager needs lib/akacross '
			.. '(scale, style, window, cursor, app) - logins still work without it.', 0xFFAA00)
		return
	end
	window[0] = not window[0]
	if window[0] then
		pageId = 0
		editAcc = false
		selectAcc = -1
	end
end

-- The bind set (akacross.hotkeys, UI-free): made before main() loads the
-- config, so it holds the shipped chords; `menu` adds the Menu key (unbound).
local bindSet = hotkeysM.set{binds = Keybinds, menu = toggleManager, log = log}

-- ===========================================================================
-- Secure password storage (AES-256 via crypto_lua). Passwords are encrypted on
-- disk, plain only in memory. The data key is random per install,
-- machine-wrapped (this user + PC), and kept apart from the base.
-- ===========================================================================

-- The base format, the password fields and the lookups are autologin.accounts'
-- (host-tested); the crypto and the files stay here.
local xorStream = accountsM.xorStream

-- Deterministic per-system value: binds the stored key to this user + machine.
local function machineKey()
	local user = os.getenv('USERNAME') or os.getenv('USER') or 'user'
	local host = os.getenv('COMPUTERNAME') or 'pc'
	return crypto.sha256(user .. '|' .. host .. '|' .. USER_SECRET .. '|' .. SCRIPT_SECRET)
end

-- Loads the machine-wrapped data key, or generates and persists one. True only
-- when a usable key is loaded or written to disk: a key we couldn't write back
-- is never used.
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

-- One password field, "AES1:<b64 iv>:<b64 ct>" on disk; plaintext passthrough
-- while crypto is not ready, so a login never breaks.
local function encField(plain) return accountsM.encField(cryptoReady and crypto or nil, dataKey, plain) end
local function decField(stored) return accountsM.decField(cryptoReady and crypto or nil, dataKey, stored) end

local mapPasswords = accountsM.mapPasswords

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

-- Any password still ciphertext after a load+decrypt: the key and the base
-- do not belong together.
local hasEncryptedRemnant = accountsM.hasEncryptedRemnant

-- One-time move of the old plaintext config files into AppData (the caller
-- creates the directories first).
local function migrateStorage()
	-- settings: non-sensitive, plain move
	if not doesFileExist(settingsFile) and doesFileExist(oldSettingsFile) then
		local d = loadJson(oldSettingsFile)
		if d then saveJson(d, settingsFile); os.remove(oldSettingsFile) end
	end

	-- the plaintext original is retired only once the new copy loads and decrypts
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
    if not isSampLoaded() then return end
    -- the SA-MP API is SAMPFUNCS' (and it needs CLEO for its opcodes)
    if not isSampfuncsLoaded() then log.error('SAMPFUNCS (with CLEO) is required - not starting') return end

    while not isSampAvailable() do wait(100) end

	
	-- dirs first (the key write needs keyDir), then the key, the migration, the load
	createDirectory(appDataDir)
	createDirectory(keyDir)
	local keyOk = loadOrCreateDataKey()
	cryptoReady = keyOk and cryptoSelfTest()
	if not cryptoReady then
		logLine('warn', 'encryption unavailable this session; passwords will be stored WITHOUT encryption.')
	end
	migrateStorage()

	-- <= 0.3.2's hand-written autologin.json: decoded once into settings.json,
	-- kept as .v1.bak
	local legacy = not doesFileExist(cfg:path('settings')) and doesFileExist(settingsFile) and loadJson(settingsFile)
	release:register(cfg)   -- config/autologin/update.json
	cfg:load()
	-- a file in which every bind is empty gets the shipped chords back
	bindSet:repair(cfg, 'keybinds')
	-- the post-update notice, then the startup check when it is turned on
	release:start()
	if type(legacy) == 'table' then
		if type(legacy.hidepass) == 'boolean' then tSetData.hidepass = legacy.hidepass end
		if type(legacy.delay) == 'number' then tSetData.delay = math.max(500, math.min(5000, legacy.delay)) end
		cfg:save()
		os.remove(settingsFile .. '.v1.bak')
		os.rename(settingsFile, settingsFile .. '.v1.bak')
		logLine('info', 'moved autologin.json to settings.json')
	end
	loginDelay[0] = tSetData.delay
	-- the loaded scale: the Interface tab's pending value and the menus follow it
	if app then
		interfaceM.resync(tSetData.uiScale)
		app:requestScale()
	end

	if doesFileExist(accountsFile) then
		local data = loadBase(accountsFile)
		if type(data) == 'table' and not hasEncryptedRemnant(data) then
			tAccData = data
		else
			-- The base can't be decrypted with the current key (lost key, or a changed
			-- USER_SECRET / machine): recover plaintext from the original/.bak, replace
			-- the key, and re-encrypt.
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

	cmdM.register("accman", function(params)
		-- `/accman log [level|area]` works without the account manager
		params = params or ''
		local logArgs = params:match('^%s*[Ll][Oo][Gg]%f[%A]%s*(.-)%s*$')
		if logArgs then log.reply(logArgs, '/accman log') return end
		if release:command(params) then return end   -- /accman update
		toggleManager()
	end)
	log.info('ready - /accman, /accman update, /accman log%s', menuAvailable and '' or ' (no account manager: UI libraries missing)')

	-- a config file the schema had to reset was backed up first; say where
	for _, note in ipairs(cfg:notes()) do sampAddChatMessage('[autologin] ' .. note, 0xFFAA00) end

	-- Keeps the active account and session clock current while the game is
	-- alive, so onScriptTerminate needs no SAMP calls. Every frame for the bind
	-- poll; the account clock at one second.
	local nextTick = 0
	while true do
		wait(0)
		bindSet:poll()
		local now = os.clock()
		if now >= nextTick then
			nextTick = now + 1
			cfg:poll(getGameTimer())
			updateAcc()
		end
	end
end

function sampev.onSendClientJoin()
	currNick = ""
	loginSession = {}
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

function findAcc(nick, ip) return accountsM.findAcc(tAccData, nick, ip) end

function getAcc()
	local ip, port = sampGetCurrentServerAddress()
	if not ip or not port then return -1 end
	return findAcc(getNick(), ip .. ":" .. port)
end

function findDialog(id, dialog) return accountsM.findDialog(tAccData[id], dialog) end

function hidePass(password) return accountsM.hidePass(password, tSetData.hidepass) end

-- Refreshes the cached active account and rolls the session clock forward.
-- Queries SAMP (getAcc): never call it from onScriptTerminate.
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
	if scr ~= thisScriptRef then return end
	-- close the exit gate first: everything below can yield or fault
	terminating = true
	pcall(cmdM.release, quitGame)   -- our chat commands; none while the game quits
	-- Bank the final slice from cached state only: on quit samp.dll is tearing
	-- down, and SAMP reads there hit freed memory (ACCESS_VIOLATION).
	if activeAccIndex > -1 and sessionTime > 0 and tAccData[activeAccIndex] then
		tAccData[activeAccIndex][3] = os.date("%d.%m.%Y %H:%M:%S")
		tAccData[activeAccIndex][4] = (tAccData[activeAccIndex][4] or 0) + (os.time() - sessionTime)
	end
	pcall(function() cfg:flush() end)   -- file I/O, safe on quit too
	saveBase(tAccData, accountsFile)
end

-- Why a login dialog was or wasn't answered, one line in logs\akacross.log: the
-- nickname, server address and dialog id must match what was saved. Never the
-- password.
local function logLoginDialog(dialogid, style, acc, outcome)
	local ip, port = sampGetCurrentServerAddress()
	local who = ('%s @ %s:%s'):format(tostring(getNick()), tostring(ip), tostring(port))
	if acc == -1 then
		outcome = 'no saved account for that name on that server'
	elseif outcome == nil then
		local ids = {}
		for _, entry in pairs(tAccData[acc][5] or {}) do ids[#ids + 1] = tostring(entry.id) end
		outcome = 'the account has saved answers only for dialog ' .. (#ids > 0 and table.concat(ids, ', ') or '(none)')
	end
	log.info('login dialog %d (style %d) as %s: %s', dialogid, style, who, outcome)
end

function sampev.onShowDialog(dialogid, style, title, button1, button2, text)
	if accountsM.isLoginDialog(style, dialogid) then   -- an input or password box, never change-password (5)
		local acc = getAcc()
		local dialog = acc > -1 and findDialog(acc, dialogid) or -1
		local pw, outcome
		if dialog > -1 then
			local saved = tAccData[acc][5][dialog].text
			if accountsM.isCiphertext(saved) then
				-- decryption failed (key/base mismatch): never send ciphertext to the server
				outcome = 'the saved password could not be decrypted - left to the player'
				sampAddChatMessage('[autologin] Could not decrypt the saved password (key/base mismatch). Not sending it - type it, then /accman > Save replaces it.', 0xFF4747)
			else
				local step = accountsM.nextAnswer(loginSession, dialogid)
				-- shown again while the answer is still on its way: that answer covers it
				if step == 'pending' then return false end
				if step == 'answer' then
					pw = saved
					outcome = ('answering in %d ms'):format(tSetData.delay)
				else
					outcome = 'shown again after the saved answer was sent, so it was refused - left to the player'
					sampAddChatMessage('[autologin] The server asked again, so it refused the saved password. Type it, then /accman > Save replaces the saved one.', 0xFFAA00)
				end
			end
		end
		logLoginDialog(dialogid, style, acc, outcome)
		if pw then
			local session = loginSession
			lua_thread.create(function() -- a delay: answering instantly logs in too fast
				wait(tSetData.delay)
				if session ~= loginSession then return end   -- reconnected meanwhile: not this server's dialog
				accountsM.answerSent(session, dialogid)
				-- list item -1, as the client sends for an input or password box:
				-- open.mp drops any other value silently
				sampSendDialogResponse(dialogid, 1, -1, tostring(pw))
			end)
			return false
		end
		-- not answered: whatever the player types lands on the Save tab
		dialogData.check = true
		dialogData.id = dialogid
		dialogData.title = title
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

-- Escape closes the focused window, arbitrated across scripts by akacross.window.
function onWindowMessage(msg, wparam, lparam)
	-- an armed rebind takes the key first (Escape cancels the rebind)
	if bindSet:message(msg, wparam, lparam) then return end
	if menuAvailable then windowM.escapeKey(msg, wparam, lparam) end
end


-- A tab bar, not a MenuBar: ImGui puts a MenuBar exactly where the registry
-- paints its title bar, and the two can't coexist. The tabs only move
-- `pageId`; the page chain below draws the page.
local PAGES = {
	{id = 0, label = 'Accounts'},
	{id = 1, label = 'Save'},
	{id = 2, label = 'Settings'},
	{id = 3, label = 'Interface'},
	{id = 4, label = 'Updates'},
}

-- The Interface tab every mod carries (akacross.interface): the menu scale
-- behind Apply/Revert, committed by the app before the next frame.
local INTERFACE_OPTS = {
	onApply = function() app:requestScale() end,
	factors = {
		{label = 'Menus', value = function() return scaleM.get() end},
		{label = 'Resolution', value = function() return scaleM.auto() end},
	},
	-- the Menu key's editor row, under the scale
	extras = function() bindSet:render() end,
}

-- ImGuiTabItemFlags_SetSelected, so /accman can still land on Accounts: an
-- outside write to pageId is a request honoured for one frame. The literal is
-- the fallback where mimgui doesn't expose the enum.
local TAB_SET_SELECTED = 2
do
	local ok, lib = pcall(function() return require('akacross.mimgui').lib end)
	if ok and lib then
		local okFlag, value = pcall(function() return lib.ImGuiTabItemFlags_SetSelected end)
		if okFlag and type(value) == 'number' then TAB_SET_SELECTED = value end
	end
end

local pendingPage, lastDrawnPage = nil, nil

-- Page layout in scaled pixels, built once and rebuilt on a scale change (the
-- window is scaleM.i(700) x scaleM.i(500), so its contents must scale with it).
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
	-- the position depends on the live window size: reused, not baked
	L.emptyPos   = L.emptyPos or imgui.ImVec2(0, 0)
end
if menuAvailable then
	buildLayout()
	scaleM.onRebuild(buildLayout)
end

local function drawAccman()
	-- Someone wrote pageId behind the tab bar's back (/accman); honour it once.
	if pendingPage == nil and pageId ~= lastDrawnPage then
		pendingPage = pageId
	end

	updateUiM.banner(release)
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
			-- account data goes in as an argument: igText is printf, and a '%' in a
			-- nickname or address would be read as a format specifier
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
			-- the captured answer: the likeliest string here to carry a '%'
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

		if imgui.Selectable(tostring(u8m("Hide passwords")), false, imgui.SelectableFlags.SpanAllColumns) then
			tSetData.hidepass = not tSetData.hidepass
			cfg:touch()
		end
		imgui.NextColumn()
		imgui.Text(u8m(tSetData.hidepass and "On" or "Off")); imgui.NextColumn()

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
			cfg:touch()
		end
		imgui.PopItemWidth()
		imgui.NextColumn()

		imgui.Columns(1)
	elseif pageId == 3 then
		INTERFACE_OPTS.uiScale = tSetData.uiScale
		interfaceM.render(INTERFACE_OPTS)
	elseif pageId == 4 then
		updateUiM.tab(release)
	end
	if count == 0 and pageId < 2 then
		local size = imgui.GetWindowSize()
		L.emptyPos.x, L.emptyPos.y = size.x / 2 - L.emptyDx, size.y / 2 + L.emptyDy
		imgui.SetCursorPos(L.emptyPos)
		imgui.PushStyleColor(imgui.Col.ChildBg, CHIP_BG)
		imgui.PushStyleVar(imgui.StyleVar.WindowPadding, L.emptyPad)
		imgui.PushStyleVar(imgui.StyleVar.ChildRounding, L.emptyRound)
		imgui.BeginChild("##bgEmpty", L.emptySize, imgui.ChildFlags.AlwaysUseWindowPadding)
		imgui.Text(u8'  List is empty ...')
		imgui.EndChild()
		imgui.PopStyleVar(2)
		imgui.PopStyleColor()
	end
	if selectAcc > -1 then
		imgui.SetCursorPos(L.detailPos)
		imgui.PushStyleColor(imgui.Col.ChildBg, PANEL_BG)
		imgui.BeginChild("##bgTwo", L.detailSize, imgui.ChildFlags.AlwaysUseWindowPadding)
		if pageId == 0 then
			local data = tAccData[selectAcc]
			imgui.Text("%s", u8(data[1]))
			imgui.Separator()
			imgui.Text("%s", u8m("Server: " .. data[2]))
			imgui.Text("%s", u8m("Activity: " .. data[3]))
			imgui.Text("%s", u8m("Total online: " .. math.floor(data[4] / 3600) .. " h."))
			imgui.PushStyleColor(imgui.Col.ChildBg, NO_BG)
			imgui.Columns(2, nil, false)
			imgui.Separator()
			imgui.SetColumnWidth(-1, L.detailCols[1]); imgui.Text(u8m("Dialogue:")); imgui.NextColumn()
			imgui.SetColumnWidth(-1, L.detailCols[2]); imgui.Text(u8m("Password:")); imgui.NextColumn()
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
							if imgui.Button(u8m("Copy password"), L.popupBtn) then
								if type(v.text) == 'string' and v.text:find('^AES1:') then
									sampAddChatMessage('[autologin] That password could not be decrypted; nothing copied.', 0xFF4747)
								else
									setClipboardText(v.text)
								end
								imgui.CloseCurrentPopup()
							end
							if imgui.Button(u8m("To remove the password"), L.popupBtn) then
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

				if imgui.Button(u8m("Save"), L.btn) then
					tAccData[selectAcc][1] = u8(str(editData.nick))
					tAccData[selectAcc][2] = u8(str(editData.server))
					editAcc = false
					saveBase(tAccData, accountsFile)
				end
				if imgui.Button(u8m("Cancel"), L.btn) then
					editAcc = false
				end
				imgui.Separator()
			end
			if imgui.Button(u8m("Connect"), L.btn) then
				updateAcc()
				local ip, port = string.match(data[2], "(.+)%:(%d+)")
				sampConnectToServer(ip, tonumber(port))
				sampSetLocalPlayerName(data[1])
				currNick = data[1]
			end
			if imgui.Button(u8m("Change data"), L.btn) then
				editAcc = not editAcc
				setBuffer(editData.nick, editAcc and data[1] or "")
				setBuffer(editData.server, editAcc and data[2] or "")
			end
			if imgui.Button(u8m("Delete all data"), L.btn) then
				table.remove(tAccData, selectAcc)
				selectAcc = -1
				saveBase(tAccData, accountsFile)
			end
			if imgui.Button(u8m("Exit"), L.btn) then 
				selectAcc = -1 
			end
		elseif pageId == 1 then
			local data = dialogResponses[selectAcc]
			local text = u8m("You are going to save the password for your account " .. data.nick .. " on the server " .. data.ip .. ".\n\nBy selecting save you agree to the unencrypted storage of your personal data.\n\nThe database is stored strictly on your PC, but is not protected from interference of other plug-ins/scripts/programs.\n\nYou confirm save?")
			-- printf, and the text carries a nickname and a server address
			imgui.TextWrapped("%s", text)
			if imgui.Button(u8m("Save password"), L.btn) then
				-- replaces an answer already saved for this dialog (a refused or changed
				-- password); dialog 5 (change password) is never captured
				local _, how = accountsM.saveAnswer(tAccData, data.nick, data.ip, data.id, data.text, os.date("%d.%m.%Y %H:%M:%S"))
				log.info('saved the answer to dialog %d for %s @ %s (%s)', data.id, tostring(data.nick), tostring(data.ip), how)
				selectAcc = -1
				saveBase(tAccData, accountsFile)
			end
			if imgui.Button(u8m("Exit##2"), L.btn) then 
				selectAcc = -1 
			end
		end
		imgui.EndChild()
		imgui.PopStyleColor()
	end
end

-- The window, on akacross.window. Centred at load; nothing persists the
-- position, so it re-centres each session.
local windowPos
do
	local sw, sh = getScreenResolution()
	windowPos = imgui.ImVec2(sw / 2, sh / 2)
end

if menuAvailable then
	-- akacross.app: boot and re-bake order, the registry with the shared title
	-- bar, the frame and its cursor/layer wiring. The manager is for the login
	-- screen, so the `spawned` and `playing` guards are relaxed.
	app = appM.new{
		imgui = imgui, scale = scaleM, style = styleM, window = windowM, cursor = cursorM,
		notification = notification, fontAtlas = fontAtlasM,
		name = scriptName, label = 'AL', log = log,
		alive = function() return not terminating end,
		accent = ACCENT, accentDim = ACCENT_DIM, uiScale = tSetData.uiScale,
		guards = {spawned = false, playing = false},
		cursorLog = log.scope('cursor').line,
	}
	local windows = app.windows

	windows:add(u8('Autologin'), {
		open = window,
		pos = windowPos,
		pivot = imgui.ImVec2(0.5, 0.5),
		size = imgui.ImVec2(WINDOW_W, WINDOW_H),
		-- NoTitleBar adopts the registry's drawn strip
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
		-- guarded: an error mid-draw must not skip the End the registry pairs
		draw = function()
			local ok, err = pcall(drawAccman)
			if not ok then logLine('error', 'accman draw error: ' .. tostring(err)) end
		end,
	})

	updateUiM.attach(release, app)
	app:start()

	cursorM.register('autologin:accman', {
		condition = function() return window[0] end,
		cursor = true,
		input  = true,
		lock   = false,
		quiet  = true   -- the Autologin window's open flag, which windows:idle() reads
	})
else
	logLine('warn', 'lib/akacross is incomplete - the account manager is '
		.. 'unavailable; logins still work. /accman will say so.')
end

function isTableEmpty(t)
    return type(t) == "table" and next(t) == nil
end

-- Staged: written to <path>.new, then swapped in with the old file kept as
-- <path>.bak, so a crash or full disk can't truncate account.base. The rename
-- falls back to a byte copy (Wine/Windows refuse a rename while a handle is open).
function saveJson(data, path)
    if not data or not path or isTableEmpty(data) then
		return false
	end
    local staging = path .. '.new'
    local file = io.open(staging, "w")
    if not file then return false end
    local ok = pcall(function() file:write(encodeJson(data)) end)
    file:close()
    if not ok then os.remove(staging) return false end
    os.remove(path .. '.bak')
    os.rename(path, path .. '.bak')
    if not os.rename(staging, path) then
        local src, dst = io.open(staging, 'rb'), io.open(path, 'wb')
        if not (src and dst) then
            if src then src:close() end
            if dst then dst:close() end
            os.rename(path .. '.bak', path)
            return false
        end
        dst:write(src:read('*a')); dst:close(); src:close()
        os.remove(staging)
    end
    return true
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
