script_name("autologin")
script_author("akacross")
script_version("0.2")
script_url("http://akacross.net/")
imgui, vkeys, ec, ev = require 'imgui', require 'vkeys', require 'encoding', require 'lib.samp.events'
path = getWorkingDirectory() .. '\\config\\' cfg = path .. 'autologin.ini' base = path .. 'account.base'
bMainWindow, tSetData, tAccData, iShowListId, iSelectItem, iSessTime, bEditAcc, sInput = imgui.ImBool(false), {}, {}, 0, -1, 0, false, {imgui.ImBuffer(128),imgui.ImBuffer(128)}
tDialogData, tDialogInfo, glyph_ranges, bigFont = {check = false,id = -1,title = ''}, {}, nil, nil
ec.default = 'CP1251' u8 = ec.UTF8

function main()
	if not isSampLoaded() or not isSampfuncsLoaded() then return end
	if not doesDirectoryExist(path) then createDirectory(path) end
	if doesFileExist(cfg) then loadIni(false) else blankIni(false) end
	if doesFileExist(base) then loadIni(true) else blankIni(true) end
	repeat wait(0) until isSampAvailable()
	sampRegisterChatCommand("accman", function() bMainWindow.v = not bMainWindow.v end)
	sampfuncsLog("(Autologin: /accman)")
	if getAcc() > -1 then iSessTime = os.time() end
	while true do wait(0) imgui.Process = bMainWindow.v end
end

--[[function imgui.BeforeDrawFrame()
    if not fontChanged then
        fontChanged = true
        glyph_ranges = imgui.GetIO().Fonts:GetGlyphRangesCyrillic()
        imgui.GetIO().Fonts:Clear()
        imgui.GetIO().Fonts:AddFontFromFileTTF(getFolderPath(0x14) .. '\\arialbd.ttf', 14, nil, glyph_ranges)
		bigFont = imgui.GetIO().Fonts:AddFontFromFileTTF(getFolderPath(0x14) .. '\\arialbd.ttf', 18, nil, glyph_ranges)
		imgui.RebuildFonts()
    end
end]]

function imgui.OnDrawFrame()
	local iScreenWidth, iScreenHeight = getScreenResolution()
	imgui.SetNextWindowPos(imgui.ImVec2(iScreenWidth / 2, iScreenHeight / 2), imgui.Cond.FirstUseEver, imgui.ImVec2(0.5, 0.5))
	imgui.SetNextWindowSize(imgui.ImVec2(700, 500), imgui.Cond.FirstUseEver)
	imgui.Begin(u8("Autologin"), bMainWindow, imgui.WindowFlags.NoResize + imgui.WindowFlags.NoMove + imgui.WindowFlags.NoCollapse + imgui.WindowFlags.MenuBar)
	if imgui.BeginMenuBar() then
		if imgui.MenuItem(u8"Accounts") then
			iShowListId = 0
			iSelectItem = -1
		end
		if imgui.MenuItem(u8"Save") then
			iShowListId = 1
			iSelectItem = -1
		end
		if imgui.MenuItem(u8"Settings") then
			iShowListId = 2
			iSelectItem = -1
		end
		imgui.EndMenuBar()
	end
	local count = 0
	if iShowListId == 0 then
		local acc = getAcc()
		imgui.Columns(4, _, false)
		imgui.SetColumnWidth(-1, 180); imgui.Text(u8"Nickname"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 180); imgui.Text(u8"Server"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 200); imgui.Text(u8"Last activity"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 100); imgui.Text(u8"Online"); imgui.NextColumn()
		for k, v in pairs(tAccData) do
			local push = false
			count = count + 1
			if acc > -1 and acc == k and k ~= iSelectItem then
				imgui.PushStyleColor(imgui.Col.Header, imgui.ImColor(30, 101, 73, 50):GetVec4())
				push = true
			end
			if imgui.Selectable(tostring(v[1]) .. "##" .. k, k == iSelectItem or push, imgui.SelectableFlags.SpanAllColumns) then
				iSelectItem = k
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
		imgui.Columns(1)
	elseif iShowListId == 1 then
		imgui.Columns(5, _, false)
		imgui.SetColumnWidth(-1, 160); imgui.Text(u8"Dialogue[ID]"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Nickname"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Server"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Entry"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Time"); imgui.NextColumn()
		for k, v in pairs(tDialogInfo) do
			print(tostring(string.gsub(v.title, "%{.*%}", "") .. "[" .. v.id .. "]"))
			if tostring(string.gsub(v.title, "%{.*%}", "")) == 'Login' then
				count = count + 1
				if imgui.Selectable(tostring(u8(string.gsub(v.title, "%{.*%}", "") .. "[" .. v.id .. "]")) .. "##" .. k, k == iSelectItem, imgui.SelectableFlags.SpanAllColumns) then
					iSelectItem = k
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
		end
		imgui.Columns(1)
	elseif iShowListId == 2 then
		imgui.Columns(2, _, false)
		imgui.SetColumnWidth(-1, 500); imgui.Text(u8"Parameter"); imgui.NextColumn()
		imgui.SetColumnWidth(-1, 150); imgui.Text(u8"Status"); imgui.NextColumn()
		if imgui.Selectable(tostring(u8("Hide passwords")), false, imgui.SelectableFlags.SpanAllColumns) then
			tSetData.hidepass = not tSetData.hidepass saveIni(false)
		end
		imgui.NextColumn()
		imgui.Text(u8(tSetData.hidepass and "On" or "Off")); imgui.NextColumn()
		imgui.Columns(1)
		delay = imgui.ImInt(tSetData.delay)
		if imgui.DragInt(u8'Login Delay', delay, 0.5, 0, 5000) then
			tSetData.delay = delay.v
			saveIni(false)
		end
	end
	if count == 0 and iShowListId < 2 then
		local size = imgui.GetWindowSize()
		imgui.SetCursorPos(imgui.ImVec2(size.x / 2 - 55, size.y / 2 + 10))
		imgui.PushStyleColor(imgui.Col.ChildWindowBg, imgui.ImColor(40, 142, 110, 50):GetVec4())
		imgui.PushStyleVar(imgui.StyleVar.WindowPadding, imgui.ImVec2(4.0, 2.0))
		imgui.PushStyleVar(imgui.StyleVar.ChildWindowRounding, 10.0)
		imgui.BeginChild("##bgEmpty", imgui.ImVec2(110, 20), false, imgui.WindowFlags.AlwaysUseWindowPadding)
		imgui.Text(u8'  List is empty ...')
		imgui.EndChild()
		imgui.PopStyleVar(2)
		imgui.PopStyleColor()
	end
	if iSelectItem > -1 then
		imgui.SetCursorPos(imgui.ImVec2(451, 44))
		imgui.PushStyleColor(imgui.Col.ChildWindowBg, imgui.ImColor(12, 52, 40, 235):GetVec4())
		imgui.BeginChild("##bgTwo", imgui.ImVec2(247, 454), false, imgui.WindowFlags.AlwaysUseWindowPadding)
		if iShowListId == 0 then
			local data = tAccData[iSelectItem]
			--imgui.PushFont(bigFont)
			imgui.Text(u8(data[1]))
			--imgui.PopFont()
			imgui.Separator()
			imgui.Text(u8("Server: " .. data[2]))
			imgui.Text(u8("Activity: " .. data[3]))
			imgui.Text(u8("Total online: " .. math.floor(data[4] / 3600) .. " h."))
			imgui.PushStyleColor(imgui.Col.ChildWindowBg, imgui.ImColor(0, 0, 0, 0):GetVec4())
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
					imgui.Selectable(tostring(v.id), false, imgui.SelectableFlags.SpanAllColumns)
					if imgui.BeginPopupContextItem() then
						if imgui.Button(u8("Copy password"), imgui.ImVec2(150, 0)) then
							setClipboardText(v.text)
							imgui.CloseCurrentPopup()
						end
						if imgui.Button(u8("To remove the password"), imgui.ImVec2(150, 0)) then -- needs fixing
							tAccData[iSelectItem][5][k] = nil
							imgui.CloseCurrentPopup()
							saveIni(true)
						end
						imgui.EndPopup()
					end
					imgui.NextColumn()
					imgui.Text(tostring(hidePass(v.text)))
					imgui.NextColumn()
				end
			end
			imgui.Separator()
			imgui.Columns(1)
			imgui.PopStyleColor()
			if bEditAcc then
				imgui.PushItemWidth(215)
				imgui.InputText("##nick", sInput[1])
				imgui.InputText("##server", sInput[2])
				imgui.PopItemWidth()
				if imgui.Button(u8("Save"), imgui.ImVec2(215, 0)) then
					tAccData[iSelectItem][1] = sInput[1].v
					tAccData[iSelectItem][2] = sInput[2].v
					bEditAcc = false
				end
				imgui.Separator()
			end
			if imgui.Button(u8("Connect"), imgui.ImVec2(215, 0)) then
				updateAcc()
				local ip, port = string.match(data[2], "(.+)%:(%d+)")
				sampConnectToServer(ip, tonumber(port))
				sampSetLocalPlayerName(data[1])
			end
			if imgui.Button(u8("Change data"), imgui.ImVec2(215, 0)) then
				bEditAcc = not bEditAcc
				if bEditAcc then
					sInput[1].v = data[1]
					sInput[2].v = data[2]
					saveIni(true)
				end
			end
			if imgui.Button(u8("Delete all data"), imgui.ImVec2(215, 0)) then -- needs fixing
				table.remove(tAccData, iSelectItem)
				--tAccData[iSelectItem] = nil 
				iSelectItem = -1 
				saveIni(true)
			end
			if imgui.Button(u8("Exit"), imgui.ImVec2(215, 0)) then iSelectItem = -1 end
		elseif iShowListId == 1 then
			local data = tDialogInfo[iSelectItem]
			imgui.TextWrapped(u8("You are going to save the password for your account " .. data.nick .. " on the server " .. data.ip .. ".\n\nBy selecting save you agree to the unencrypted storage of your personal data.\the database is stored strictly on your PC, but is not protected from interference of other plug-ins/scripts/programs.\n\nYou confirm save?"))
			if imgui.Button(u8("Save password"), imgui.ImVec2(215, 0)) then
				local id = findAcc(data.nick, data.ip)
				if id > -1 then
					local dId = findDialog(id, data.id)
					if dId == -1 then table.insert(tAccData[id][5], {id = data.id,text = data.text}) end
				else
					table.insert(tAccData, {data.nick,data.ip,os.date("%d.%m.%Y %H:%M:%S"),0,{{id = data.id,text = data.text}}})
				end
				iSelectItem = -1
				saveIni(true)
			end
			if imgui.Button(u8("Exit##2"), imgui.ImVec2(215, 0)) then iSelectItem = -1 end
		end
		imgui.EndChild()
		imgui.PopStyleColor()
	end
	imgui.End()
end

function ev.onShowDialog(dialogid, style, title, button1, button2, text)
	if style == 1 or style == 3 then
		local acc = getAcc()
		local bool = false
		if acc > -1 then
			local dialog = findDialog(acc, dialogid)
			if dialog > -1 then
				lua_thread.create(sendlogin, dialogid, 1, 0, tostring(tAccData[acc][5][dialog].text), tSetData.delay)
				return false
			else
				bool = true
			end
		else
			bool = true
		end
		if bool then
			tDialogData.check = true
			tDialogData.id = dialogid
			tDialogData.title = title
		end
	else
		tDialogData.check = false
		tDialogData.id = -1
		tDialogData.title = ""
	end
end

function ev.onSendDialogResponse(dialogid, button, list, text)
	if tDialogData.check and tDialogData.id == dialogid and button == 1 then
		local ip, port = sampGetCurrentServerAddress()
		table.insert(tDialogInfo, {
			id = dialogid,
			title = tDialogData.title,
			text = text,
			time = os.date("%H:%M:%S"),
			ip = ip .. ":" .. port,
			nick = tostring(sampGetPlayerNickname(select(2, sampGetPlayerIdByCharHandle(PLAYER_PED))))
		})
		tDialogData.check = false
		tDialogData.id = -1
		tDialogData.title = ""
	end
end

function ev.onPlayerQuit(playerId, reason) 
	updateAcc()
end

function onWindowMessage(msg, wparam, lparam)
	if msg == 0x100 or msg == 0x101 then
		if (wparam == vkeys.VK_ESCAPE and bMainWindow.v) and not isPauseMenuActive() then
			consumeWindowMessage(true, false)
			if msg == 0x101 then
				bMainWindow.v = false
			end
		end
	end
end

function blankIni(data)
	if data then
		tAccData = {}
		saveIni(true)
	else
		tSetData = {hidepass = false, delay = 500}
		saveIni(false)
	end
end

function loadIni(data)
	if data then
		local f = io.open(base, "r")
		if f then
			tAccData = decodeJson(f:read("*all"))
			f:close()
		end
	else
		local f = io.open(cfg, "r")
		if f then
			tSetData = decodeJson(f:read("*all"))
			f:close()
		end
	end
end

function saveIni(data)
	if data then
		if table.maxn(tAccData) > 0 then
			local f = io.open(base, "w")
			f:close()
			if f then
				f = io.open(base, "r+")
				f:write(encodeJson(tAccData))
				f:close()
			end
		end
	else
		if type(tSetData) == "table" then
			local f = io.open(cfg, "w")
			f:close()
			if f then
				f = io.open(cfg, "r+")
				f:write(encodeJson(tSetData))
				f:close()
			end
		end
	end
end

function hidePass(password)
	return tSetData.hidepass and string.gsub(password, ".", "*") or password
end

function findDialog(id, dialog)
	for k, v in pairs(tAccData[id][5]) do
		if v.id == dialog then
			return k
		end
	end
	return -1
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
	local nick, ip, port  = tostring(sampGetPlayerNickname(select(2, sampGetPlayerIdByCharHandle(PLAYER_PED)))), sampGetCurrentServerAddress()
	return findAcc(nick, ip .. ":" .. port)
end

function updateAcc()
	local acc = getAcc()
	if acc > -1 then
		tAccData[acc][3] = os.date("%d.%m.%Y %H:%M:%S")
		if iSessTime > 0 then
			tAccData[acc][4] = tAccData[acc][4] + (os.time() - iSessTime)
			iSessTime = os.time()
		end
	end
end

function sendlogin(dialogid, button, list, text, delay)
	wait(delay) sampSendDialogResponse(dialogid, button, list, text)
end

function apply_style()
	local s = imgui.GetStyle()
	local clrs = s.Colors
	local clr = imgui.Col
	local im4 = imgui.ImVec4
	local im2 = imgui.ImVec2
	s.WindowPadding = im2(15, 15)
	s.WindowRounding = 6.0
	s.FramePadding = im2(5, 5)
	s.FrameRounding = 4.0
	s.ItemSpacing = im2(12, 8)
	s.ItemInnerSpacing = im2(8, 6)
	s.IndentSpacing = 25.0
	s.ScrollbarSize = 15.0
	s.ScrollbarRounding = 9.0
	s.GrabMinSize = 5.0
	s.GrabRounding = 3.0
	clrs[clr.Text] = im4(0.80, 0.80, 0.83, 1.00)
	clrs[clr.TextDisabled] = im4(0.24, 0.23, 0.29, 1.00)
	clrs[clr.WindowBg] = im4(0.06, 0.05, 0.07, 1.00)
	clrs[clr.ChildWindowBg] = im4(0.07, 0.07, 0.09, 1.00)
	clrs[clr.PopupBg] = im4(0.07, 0.07, 0.09, 1.00)
	clrs[clr.Border] = im4(0.80, 0.80, 0.83, 0.88)
	clrs[clr.BorderShadow] = im4(0.92, 0.91, 0.88, 0.00)
	clrs[clr.FrameBg] = im4(0.10, 0.09, 0.12, 1.00)
	clrs[clr.FrameBgHovered] = im4(0.24, 0.23, 0.29, 1.00)
	clrs[clr.FrameBgActive] = im4(0.56, 0.56, 0.58, 1.00)
	clrs[clr.TitleBg] = im4(0.76, 0.31, 0.00, 1.00)
	clrs[clr.TitleBgCollapsed] = im4(1.00, 0.98, 0.95, 0.75)
	clrs[clr.TitleBgActive] = im4(0.80, 0.33, 0.00, 1.00)
	clrs[clr.MenuBarBg] = im4(0.10, 0.09, 0.12, 1.00)
	clrs[clr.ScrollbarBg] = im4(0.10, 0.09, 0.12, 1.00)
	clrs[clr.ScrollbarGrab] = im4(0.80, 0.80, 0.83, 0.31)
	clrs[clr.ScrollbarGrabHovered] = im4(0.56, 0.56, 0.58, 1.00)
	clrs[clr.ScrollbarGrabActive] = im4(0.06, 0.05, 0.07, 1.00)
	clrs[clr.ComboBg] = im4(0.19, 0.18, 0.21, 1.00)
	clrs[clr.CheckMark] = im4(1.00, 0.42, 0.00, 0.53)
	clrs[clr.SliderGrab] = im4(1.00, 0.42, 0.00, 0.53)
	clrs[clr.SliderGrabActive] = im4(1.00, 0.42, 0.00, 1.00)
	clrs[clr.Button] = im4(0.10, 0.09, 0.12, 1.00)
	clrs[clr.ButtonHovered] = im4(0.24, 0.23, 0.29, 1.00)
	clrs[clr.ButtonActive] = im4(0.56, 0.56, 0.58, 1.00)
	clrs[clr.Header] = im4(0.10, 0.09, 0.12, 1.00)
	clrs[clr.HeaderHovered] = im4(0.56, 0.56, 0.58, 1.00)
	clrs[clr.HeaderActive] = im4(0.06, 0.05, 0.07, 1.00)
	clrs[clr.ResizeGrip] = im4(0.00, 0.00, 0.00, 0.00)
	clrs[clr.ResizeGripHovered] = im4(0.56, 0.56, 0.58, 1.00)
	clrs[clr.ResizeGripActive] = im4(0.06, 0.05, 0.07, 1.00)
	clrs[clr.CloseButton] = im4(0.40, 0.39, 0.38, 0.16)
	clrs[clr.CloseButtonHovered] = im4(0.40, 0.39, 0.38, 0.39)
	clrs[clr.CloseButtonActive] = im4(0.40, 0.39, 0.38, 1.00)
	clrs[clr.PlotLines] = im4(0.40, 0.39, 0.38, 0.63)
	clrs[clr.PlotLinesHovered] = im4(0.25, 1.00, 0.00, 1.00)
	clrs[clr.PlotHistogram] = im4(0.40, 0.39, 0.38, 0.63)
	clrs[clr.PlotHistogramHovered] = im4(0.25, 1.00, 0.00, 1.00)
	clrs[clr.TextSelectedBg] = im4(0.25, 1.00, 0.00, 0.43)
	clrs[clr.ModalWindowDarkening] = im4(1.00, 0.98, 0.95, 0.73)
end
apply_style()