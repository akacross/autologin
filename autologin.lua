script_name("autologin")
script_author("akacross")
script_version("0.2.5h2")
script_url("http://akacross.net/")

require "moonloader"
local ffi = require 'ffi'
local imgui = require 'mimgui'
local encoding = require 'encoding'
local sampev = require 'lib.samp.events'

encoding.default = 'CP1251'
local u8 = encoding.UTF8

local workingDir = getWorkingDirectory()
local configPath = workingDir .. '\\config\\' 
local settingsFile = configPath .. 'autologin.json'
local accountsFile = configPath .. 'account.base'

local new, str, sizeof, copy = imgui.new, ffi.string, ffi.sizeof, ffi.copy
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

function main()
    if not isSampLoaded() then return end

    while not isSampAvailable() do wait(100) end

	createDirectory(configPath)

	if doesFileExist(settingsFile) then
		local data = loadJson(settingsFile)
		if data then
			tSetData = deepCopy(data)
		end
	else
		saveJson(tSetData, settingsFile)
	end

	if doesFileExist(accountsFile) then
		local data = loadJson(accountsFile)
		if data then
			tAccData = deepCopy(data)
		end
	else
		saveJson(tAccData, accountsFile)
	end

	sampRegisterChatCommand("accman", function()
		window[0] = not window[0]
		if window[0] then
			--framePool.HideCursor = false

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
-- NOT be called from onScriptTerminate — see the note there.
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
		saveJson(tAccData, accountsFile)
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
					sampSendDialogResponse(dialogid, 1, 0, tostring(tAccData[acc][5][dialog].text))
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

function onWindowMessage(msg, wparam, lparam)
	if msg == 0x100 or msg == 0x101 then
		if (wparam == VK_ESCAPE and window[0]) and not isPauseMenuActive() then
			consumeWindowMessage(true, false)
			if msg == 0x101 then
				window[0] = false
			end
		end
	end
end

imgui.OnInitialize(function()
    imgui.GetIO().IniFilename = nil
	local color = {r = 30 / 255, g = 101 / 255, b = 73 / 255, a = 1}
	apply_custom_style(color)
end)

function apply_custom_style(color)
    imgui.SwitchContext()
    local ImVec4 = imgui.ImVec4
    local ImVec2 = imgui.ImVec2
    local style = imgui.GetStyle()
	style.WindowRounding = 0
	style.WindowPadding = ImVec2(8, 8)
	style.WindowTitleAlign = ImVec2(0.5, 0.5)
	style.FrameRounding = 0
	style.ItemSpacing = ImVec2(8, 4)
	style.ScrollbarSize = 10
	style.ScrollbarRounding = 3
	style.GrabMinSize = 10
	style.GrabRounding = 0
	style.Alpha = 1
	style.FramePadding = ImVec2(4, 3)
	style.ItemInnerSpacing = ImVec2(4, 4)
	style.TouchExtraPadding = ImVec2(0, 0)
	style.IndentSpacing = 21
	style.ColumnsMinSpacing = 6
	style.ButtonTextAlign = ImVec2(0.5, 0.5)
	style.DisplayWindowPadding = ImVec2(22, 22)
	style.DisplaySafeAreaPadding = ImVec2(4, 4)
	style.AntiAliasedLines = true
	style.CurveTessellationTol = 1.25
    local colors = style.Colors
    local clr = imgui.Col
    colors[clr.FrameBg]                = ImVec4(color.r, color.g, color.b, 0.7)
	colors[clr.FrameBgHovered]         = ImVec4(color.r, color.g, color.b, 0.4)
	colors[clr.FrameBgActive]          = ImVec4(color.r, color.g, color.b, 0.9)
	colors[clr.TitleBg]                = ImVec4(color.r, color.g, color.b, 1.0)
	colors[clr.TitleBgActive]          = ImVec4(color.r, color.g, color.b, 1.0)
	colors[clr.TitleBgCollapsed]       = ImVec4(color.r, color.g, color.b, 0.79)
    colors[clr.CheckMark]              = ImVec4(color.r + 0.13, color.g + 0.13, color.b + 0.13, 1.00)
    colors[clr.SliderGrab]             = ImVec4(0.88, 0.26, 0.24, 1.00)
    colors[clr.SliderGrabActive]       = ImVec4(0.98, 0.26, 0.26, 1.00)
    colors[clr.Button]                 = ImVec4(color.r, color.g, color.b, 0.8)
	colors[clr.ButtonHovered]          = ImVec4(color.r, color.g, color.b, 0.63)
	colors[clr.ButtonActive]           = ImVec4(color.r, color.g, color.b, 1.0)
	colors[clr.Header]                 = ImVec4(color.r, color.g, color.b, 0.6)
	colors[clr.HeaderHovered]          = ImVec4(color.r, color.g, color.b, 0.43)
	colors[clr.HeaderActive]           = ImVec4(color.r, color.g, color.b, 0.8)
    colors[clr.Separator]              = colors[clr.Border]
    colors[clr.SeparatorHovered]       = ImVec4(0.75, 0.10, 0.10, 0.78)
    colors[clr.SeparatorActive]        = ImVec4(0.75, 0.10, 0.10, 1.00)
    colors[clr.ResizeGrip]             = ImVec4(color.r, color.g, color.b, 0.8)
	colors[clr.ResizeGripHovered]      = ImVec4(color.r, color.g, color.b, 0.63)
	colors[clr.ResizeGripActive]       = ImVec4(color.r, color.g, color.b, 1.0)
    colors[clr.TextSelectedBg]         = ImVec4(0.98, 0.26, 0.26, 0.35)
    colors[clr.Text]                   = ImVec4(1.00, 1.00, 1.00, 1.00)
    colors[clr.TextDisabled]           = ImVec4(0.50, 0.50, 0.50, 1.00)
    colors[clr.WindowBg]               = ImVec4(0.06, 0.06, 0.06, 0.94)
    colors[clr.PopupBg]                = ImVec4(0.08, 0.08, 0.08, 0.94)
    colors[clr.Border]                 = ImVec4(color.r, color.g, color.b, 0.4)
    colors[clr.BorderShadow]           = ImVec4(0.00, 0.00, 0.00, 0.00)
    colors[clr.MenuBarBg]              = ImVec4(0.14, 0.14, 0.14, 1.00)
    colors[clr.ScrollbarBg]            = ImVec4(0.02, 0.02, 0.02, 0.53)
    colors[clr.ScrollbarGrab]          = ImVec4(color.r, color.g, color.b, 0.8)
    colors[clr.ScrollbarGrabHovered]   = ImVec4(0.41, 0.41, 0.41, 1.00)
    colors[clr.ScrollbarGrabActive]    = ImVec4(0.51, 0.51, 0.51, 1.00)
    colors[clr.PlotLines]              = ImVec4(0.61, 0.61, 0.61, 1.00)
    colors[clr.PlotLinesHovered]       = ImVec4(1.00, 0.43, 0.35, 1.00)
    colors[clr.PlotHistogram]          = ImVec4(0.90, 0.70, 0.00, 1.00)
    colors[clr.PlotHistogramHovered]   = ImVec4(1.00, 0.60, 0.00, 1.00)
end

imgui.OnFrame(function() return window[0] end,
function(self)
	local io = imgui.GetIO()
	local center = imgui.ImVec2(io.DisplaySize.x / 2, io.DisplaySize.y / 2)
	imgui.SetNextWindowPos(center, imgui.Cond.FirstUseEver, imgui.ImVec2(0.5, 0.5))

	imgui.SetNextWindowSize(imgui.ImVec2(700, 500), imgui.Cond.FirstUseEver)

	imgui.Begin(u8("Autologin"), window, imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse + imgui.WindowFlags.MenuBar)
	if imgui.BeginMenuBar() then
		if imgui.MenuItemBool("Accounts") then
			pageId = 0
			selectAcc = -1
		end
		if imgui.MenuItemBool("Save") then
			pageId = 1
			selectAcc = -1
		end
		if imgui.MenuItemBool("Settings") then
			pageId = 2
			selectAcc = -1
		end
		imgui.EndMenuBar()
	end
	local count = 0
	if pageId == 0 then
		local acc = getAcc()
		imgui.Columns(4, _, false)
		imgui.SetColumnWidth(-1, 180); imgui.Text(u8"Nickname"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 180); imgui.Text(u8"Server"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 200); imgui.Text(u8"Last activity"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 100); imgui.Text(u8"Online"); imgui.NextColumn()
		for k, v in pairs(tAccData) do
			local push = false
			count = count + 1
			if acc > -1 and acc == k and k ~= selectAcc then
				imgui.PushStyleColor(imgui.Col.Header, imgui.ImVec4(30 / 255, 101 / 255, 73 / 255, 50 / 255))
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
			imgui.Text(tostring(v[2]))
			imgui.NextColumn()
			imgui.Text(tostring(v[3]))
			imgui.NextColumn()
			imgui.Text(tostring(math.floor(v[4] / 3600)) .. u8" h.")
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
		imgui.Columns(5, _, false)
		imgui.SetColumnWidth(-1, 160); imgui.Text(u8"Dialogue[ID]"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Nickname"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Server"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Entry"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Time"); imgui.NextColumn()
		for k, v in pairs(dialogResponses) do
			count = count + 1
			if imgui.Selectable(tostring(u8(string.gsub(v.title, "%{.*%}", "") .. "[" .. v.id .. "]")) .. "##" .. k, k == selectAcc, imgui.SelectableFlags.SpanAllColumns) then
				selectAcc = k
			end
			imgui.NextColumn()
			imgui.Text(tostring(v.nick))
			imgui.NextColumn()
			imgui.Text(tostring(v.ip))
			imgui.NextColumn()
			imgui.Text(tostring(u8(v.text:len() > 20 and string.sub(hidePass(v.text), 1, 20) .. " .." or hidePass(v.text))))
			imgui.NextColumn()
			imgui.Text(tostring(v.time))
			imgui.NextColumn()
		end
		imgui.Columns(1)
	elseif pageId == 2 then
		imgui.Columns(2, _, false)
		imgui.SetColumnWidth(-1, 500); imgui.Text(u8"Parameter"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Status"); imgui.NextColumn()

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
		imgui.SetCursorPos(imgui.ImVec2(size.x / 2 - 55, size.y / 2 + 10))
		imgui.PushStyleColor(imgui.Col.ChildBg, imgui.ImVec4(40 / 255, 142 / 255, 110 / 255, 50 / 255))
		imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, imgui.ImVec2(4.0, 2.0))
		imgui.PushStyleVarFloat(imgui.StyleVar.ChildRounding, 10.0)
		imgui.BeginChild("##bgEmpty", imgui.ImVec2(110, 20), false, imgui.WindowFlags.AlwaysUseWindowPadding)
		imgui.Text(u8'  List is empty ...')
		imgui.EndChild()
		imgui.PopStyleVar(2)
		imgui.PopStyleColor()
	end
	if selectAcc > -1 then
		imgui.SetCursorPos(imgui.ImVec2(451, 44))
		imgui.PushStyleColor(imgui.Col.ChildBg, imgui.ImVec4(12 / 255, 52 / 255, 40 / 255, 235 / 255))
		imgui.BeginChild("##bgTwo", imgui.ImVec2(247, 448), false, imgui.WindowFlags.AlwaysUseWindowPadding)
		if pageId == 0 then
			local data = tAccData[selectAcc]
			imgui.Text(u8(data[1]))
			imgui.Separator()
			imgui.Text(u8("Server: " .. data[2]))
			imgui.Text(u8("Activity: " .. data[3]))
			imgui.Text(u8("Total online: " .. math.floor(data[4] / 3600) .. " h."))
			imgui.PushStyleColor(imgui.Col.ChildBg, imgui.ImVec4(0, 0, 0, 0))
			imgui.Columns(2, _, false)
			imgui.Separator()
			imgui.SetColumnWidth(-1, 90); imgui.Text(u8("Dialogue:")); imgui.NextColumn()
			imgui.SetColumnWidth(-1, 150); imgui.Text(u8("Password:")); imgui.NextColumn()
			imgui.Columns(1)
			imgui.Columns(2, _, false)
			imgui.SetColumnWidth(-1, 90); imgui.NextColumn()
			imgui.SetColumnWidth(-1, 150); imgui.NextColumn()
			local pData = data[5]
			if pData then
				for k, v in pairs(pData) do
					if type(v) == "table" and v.id and v.text then
						imgui.Selectable(tostring(v.id), false, imgui.SelectableFlags.SpanAllColumns)
						if imgui.BeginPopupContextItem() then
							if imgui.Button(u8("Copy password"), imgui.ImVec2(150, 0)) then
								setClipboardText(v.text)
								imgui.CloseCurrentPopup()
							end
							if imgui.Button(u8("To remove the password"), imgui.ImVec2(150, 0)) then
								table.remove(tAccData[selectAcc][5], k)
								imgui.CloseCurrentPopup()
								saveJson(tAccData, accountsFile)
							end
							imgui.EndPopup()
						end
						imgui.NextColumn()
						imgui.Text(tostring(hidePass(v.text)))
						imgui.NextColumn()
					end
				end
			end
			imgui.Separator()
			imgui.Columns(1)
			imgui.PopStyleColor()
			if editAcc then
				imgui.PushItemWidth(215)
				imgui.InputText("##nick", editData.nick, sizeof(editData.nick))
				imgui.InputText("##server", editData.server, sizeof(editData.server))
				imgui.PopItemWidth()

				if imgui.Button(u8("Save"), imgui.ImVec2(215, 0)) then
					tAccData[selectAcc][1] = u8(str(editData.nick))
					tAccData[selectAcc][2] = u8(str(editData.server))
					editAcc = false
					saveJson(tAccData, accountsFile)
				end
				if imgui.Button(u8("Cancel"), imgui.ImVec2(215, 0)) then
					editAcc = false
				end
				imgui.Separator()
			end
			if imgui.Button(u8("Connect"), imgui.ImVec2(215, 0)) then
				updateAcc()
				local ip, port = string.match(data[2], "(.+)%:(%d+)")
				sampConnectToServer(ip, tonumber(port))
				sampSetLocalPlayerName(data[1])
				currNick = data[1]
			end
			if imgui.Button(u8("Change data"), imgui.ImVec2(215, 0)) then
				editAcc = not editAcc
				copy(editData.nick, editAcc and data[1] or "", sizeof(editData.nick))
				copy(editData.server, editAcc and data[2] or "", sizeof(editData.server))
			end
			if imgui.Button(u8("Delete all data"), imgui.ImVec2(215, 0)) then
				table.remove(tAccData, selectAcc)
				selectAcc = -1
				saveJson(tAccData, accountsFile)
			end
			if imgui.Button(u8("Exit"), imgui.ImVec2(215, 0)) then 
				selectAcc = -1 
			end
		elseif pageId == 1 then
			local data = dialogResponses[selectAcc]
			local text = u8("You are going to save the password for your account " .. data.nick .. " on the server " .. data.ip .. ".\n\nBy selecting save you agree to the unencrypted storage of your personal data.\the database is stored strictly on your PC, but is not protected from interference of other plug-ins/scripts/programs.\n\nYou confirm save?")
			imgui.TextWrapped(text)
			if imgui.Button(u8("Save password"), imgui.ImVec2(215, 0)) then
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
				saveJson(tAccData, accountsFile)
			end
			if imgui.Button(u8("Exit##2"), imgui.ImVec2(215, 0)) then 
				selectAcc = -1 
			end
		end
		imgui.EndChild()
		imgui.PopStyleColor()
	end
	imgui.End()
end).HideCursor = false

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