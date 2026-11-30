--!strict
-- OpenCode Rune window plugin: Git Control (Graph, Branches, Changes + native Diff Viewer).

local plugin = require("@opencode/plugin")
local ui = require("@opencode/ui")
local state = require("@self/state")
local actions = require("@self/actions")
local viewGraph = require("@self/view_graph")
local viewBranches = require("@self/view_branches")
local viewChanges = require("@self/view_changes")
local viewDiff = require("@self/view_diff")

local HEADER = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	px = 10,
	py = 6,
	fill = "bg-strong",
	border = "border-weak",
	borderSides = { 0, 0, 1, 0 },
})

local TAB_BAR = table.freeze({
	direction = "row",
	align = "center",
	gap = 4,
	px = 8,
	py = 5,
	fill = "bg-weak",
	border = "border-weak",
	borderSides = { 0, 0, 1, 0 },
})

local TAB_ITEM = table.freeze({
	direction = "row",
	align = "center",
	gap = 5,
	px = 8,
	py = 4,
	radius = 5,
	hover = "surface-hover",
	press = "surface-press",
	cursor = "pointer",
})

return plugin.defineWindow(function(ctx)
	local store = ctx:GetService("Store")
	local diffSvc = ctx:GetService("Diff")
	local browser = ctx:GetService("Browser")

	local env: state.Env = {
		I18n = ctx:GetService("I18n"),
		Sessions = ctx:GetService("Sessions"),
		Layout = ctx:GetService("Layout"),
		Process = ctx:GetService("Process"),
		Diff = diffSvc,
		Dialog = ctx:GetService("Dialog"),
		Menu = ctx:GetService("Menu"),
		Toast = ctx:GetService("Toast"),
		Theme = ctx:GetService("Theme"),
		Images = ctx:GetService("Images"),
		System = ctx:GetService("System"),
		Workspace = ctx:GetService("Workspace"),
		Changed = ctx:CreateSignal(),
		CommitEditor = ctx:CreateEditor(),
		FilterEditor = ctx:CreateEditor(),
		TabStore = store:Value("tab", "graph" :: state.MainTab),
		DiffModeStore = store:Value("diff-mode", diffSvc:Mode()),
		DiffExpandStore = store:Value("diff-expand", false),
		GraphScopeStore = store:Value("graph-scope", "all" :: state.GraphScope),
		GraphSplitStore = store:Value("graph-split", 320),
		DiffSplitStore = store:Value("diff-split", 420),
		Repos = {},
	}

	local function routedDirectory(): string?
		local s = env.Sessions:Routed()
		if s and s.directory ~= "" then
			return s.directory
		end
		return nil
	end

	-- Debounced workspace refresh when files or diffs change.
	local pendingRefreshSeq = 0
	local function scheduleRefresh(dir: string?)
		if not dir or dir == "" then
			return
		end
		if env.Repos[dir] == nil then
			return
		end
		pendingRefreshSeq += 1
		local seq = pendingRefreshSeq
		task.delay(0.45, function()
			if pendingRefreshSeq ~= seq then
				return
			end
			local repo = env.Repos[dir]
			if repo and not repo.busy then
				actions.refresh(env, dir, true)
			end
		end)
	end

	env.Workspace.FileChanged:Connect(function()
		scheduleRefresh(routedDirectory())
	end)

	env.Diff.Changed:Connect(function()
		local hostMode = env.Diff:Mode()
		if env.DiffModeStore:Get() ~= hostMode then
			env.DiffModeStore:Set(hostMode)
		end
		scheduleRefresh(routedDirectory())
	end)

	env.Theme.Changed:Connect(function()
		state.notify(env)
	end)

	env.I18n.Changed:Connect(function()
		state.notify(env)
	end)

	env.Sessions.RoutedChanged:Connect(function()
		local dir = routedDirectory()
		if dir and env.Repos[dir] == nil then
			actions.refresh(env, dir, false)
		else
			state.notify(env)
		end
	end)

	env.CommitEditor.Changed:Connect(function()
		state.notify(env)
	end)

	env.FilterEditor.Changed:Connect(function()
		state.notify(env)
	end)

	local function renderTabButton(view: View, id: state.MainTab, label: string, icon: IconName, count: number?): UiNode
		local active = env.TabStore:Get() == id
		local children: { UiNode } = {
			ui.icon(icon, { size = 13, color = if active then "accent" else "icon-weak" }),
			ui.text(label, {
				size = 12,
				weight = if active then "semibold" else "regular",
				color = if active then "text-strong" else "text-weak",
				noWrap = true,
			}),
		}
		if count and count > 0 then
			table.insert(children, ui.badge({ text = tostring(count) }))
		end
		return ui.frame(TAB_ITEM, {
			key = `tab:{id}`,
			selected = active,
			onPress = view:Handler(function()
				if env.TabStore:Get() ~= id then
					env.TabStore:Set(id)
					state.notify(env)
				end
			end),
		}, children)
	end

	local function renderHeader(view: View, dir: string, repo: state.RepoState): UiNode
		local branchLabel = repo.status.branch
			or (if repo.status.detached then env.I18n:T("branches.detached") else "Git")
		local isRepo = repo.status.repo

		local syncParts: { UiNode } = {}
		if repo.status.ahead > 0 then
			table.insert(syncParts, ui.text(`↑{repo.status.ahead}`, { size = 11, color = "status-info", mono = true, tabular = true }))
		end
		if repo.status.behind > 0 then
			table.insert(syncParts, ui.text(`↓{repo.status.behind}`, { size = 11, color = "status-warning", mono = true, tabular = true }))
		end

		return ui.frame(HEADER, {
			ui.pill({
				text = branchLabel,
				icon = "git-branch",
				tone = if repo.status.merging then "danger" elseif repo.status.detached then "warning" else "accent",
				onPress = view:Handler(function()
					if isRepo then
						actions.checkoutPicker(env, dir)
					end
				end),
			}),
			ui.row({ gap = 4, align = "center" }, syncParts),
			ui.spacer({ grow = 1 }),
			if repo.loading or repo.busy then ui.loader({ w = 13, h = 13 }) else ui.spacer({ w = 0 }),
			ui.iconButton({
				icon = "fetch",
				label = env.I18n:T("action.fetch"),
				help = env.I18n:T("action.fetch"),
				size = "small",
				disabled = (not isRepo) or repo.busy,
				onPress = view:Handler(function()
					actions.fetch(env, dir)
				end),
			}),
			ui.iconButton({
				icon = "pull",
				label = env.I18n:T("action.pull"),
				help = env.I18n:T("action.pull"),
				size = "small",
				disabled = (not isRepo) or repo.busy,
				onPress = view:Handler(function()
					actions.pull(env, dir, false)
				end),
			}),
			ui.iconButton({
				icon = "push",
				label = env.I18n:T("action.push"),
				help = env.I18n:T("action.push"),
				size = "small",
				disabled = (not isRepo) or repo.busy or repo.status.detached,
				onPress = view:Handler(function()
					actions.push(env, dir)
				end),
			}),
			ui.iconButton({
				icon = "refresh",
				label = env.I18n:T("action.refresh"),
				help = env.I18n:T("action.refresh"),
				size = "small",
				disabled = repo.loading,
				onPress = view:Handler(function()
					actions.refresh(env, dir, true)
				end),
			}),
		})
	end

	local panelTitle = env.I18n:T("panel.title")
	ctx:AddPanel({
		id = "main",
		title = panelTitle,
		description = env.I18n:T("panel.description"),
		icon = "git-branch",
		order = 35,
		wide = true,
		width = 680,
		launcher = true,
		tabTitle = function(sessionId: string): string
			local s = env.Sessions:Get(sessionId)
			if s then
				local repo = env.Repos[s.directory]
				if repo and repo.status.repo and #repo.status.changes > 0 then
					return `{env.I18n:T("panel.title")} ({#repo.status.changes})`
				end
			end
			return env.I18n:T("panel.title")
		end,
		onFocus = function(props)
			if props.directory ~= "" then
				actions.refresh(env, props.directory, true)
			end
		end,
		render = function(view, props)
			local dir = props.directory
			if dir == "" then
				return ui.col({ grow = 1, center = true, pad = 20 }, {
					ui.text(env.I18n:T("empty.notRepo"), { size = 13, color = "text-weak" }),
				})
			end

			local repo = state.getRepo(env, dir)
			if not repo.loaded and not repo.loading then
				actions.refresh(env, dir, false)
			end

			local svgReady = 0
			if env.TabStore:Get() == "graph" then
				for _, img in repo.svgImages do
					if env.Images:State(img).status == "ready" then
						svgReady += 1
					end
				end
			end

			local memoKey = `git:{dir}`
			local memoVersion = `{env.Changed:Version()}:{env.CommitEditor:Version()}:{env.FilterEditor:Version()}:{if env.Theme:IsDark() then "d" else "l"}:{env.I18n:Locale()}:{math.floor(props.width)}:{math.floor(props.height)}:{svgReady}`

			return view:Memo(memoKey, memoVersion, function()
				local header = renderHeader(view, dir, repo)

				if not repo.loaded then
					return ui.col({ grow = 1, w = "full", h = "full", fill = "bg-base" }, {
						header,
						ui.col({ grow = 1, center = true, gap = 8 }, {
							ui.loader(),
						}),
					})
				end

				if not repo.status.repo then
					return ui.col({ grow = 1, w = "full", h = "full", fill = "bg-base" }, {
						header,
						ui.col({ grow = 1, center = true, gap = 6, pad = 20 }, {
							ui.icon("git-branch", { size = 24, color = "icon-weaker" }),
							ui.text(env.I18n:T("empty.notRepo"), { size = 13, weight = "medium", color = "text-weak" }),
							ui.text(env.I18n:T("empty.notRepoHint"), { size = 11, color = "text-weaker", textAlign = "center" }),
						}),
					})
				end

				local activeTab: state.MainTab = env.TabStore:Get()
				local tabBar = ui.frame(TAB_BAR, {
					renderTabButton(view, "graph", env.I18n:T("tab.graph"), "git-commit", nil),
					renderTabButton(view, "branches", env.I18n:T("tab.branches"), "git-branch", #repo.branches.locals),
					renderTabButton(view, "changes", env.I18n:T("tab.changes"), "git-merge", #repo.status.changes),
					ui.spacer({ grow = 1 }),
				})

				local showDiff = repo.activeDiff ~= nil or repo.loadingDiff
				local horizontalDiff = props.width >= 760
				local primaryWidth = if showDiff and horizontalDiff then math.max(300, env.DiffSplitStore:Get()) else props.width

				local tabContent: UiNode
				if activeTab == "branches" then
					tabContent = viewBranches.render(view, env, dir, repo)
				elseif activeTab == "changes" then
					tabContent = viewChanges.render(view, env, props.sessionId, dir, repo)
				else
					tabContent = viewGraph.render(view, env, props.sessionId, dir, repo, primaryWidth)
				end

				local primaryPane = ui.col({ grow = 1, w = "full", h = "full", clip = true }, {
					tabBar,
					tabContent,
				})

				local body: UiNode
				if showDiff then
					local diffPane = viewDiff.render(view, env, props.sessionId, repo)
					local splitDir: SplitDirection = if horizontalDiff then "horizontal" else "vertical"
					local splitSize = if horizontalDiff
						then math.min(env.DiffSplitStore:Get(), math.max(280, math.floor(props.width * 0.55)))
						else math.max(220, math.floor(props.height * 0.48))

					body = ui.splitPane({
						dir = splitDir,
						size = splitSize,
						minSize = 240,
						grow = 1,
						w = "full",
						h = "full",
						onResize = view:Handler(function(ev)
							if ev.size and horizontalDiff then
								env.DiffSplitStore:Set(math.floor(ev.size))
							end
						end),
					}, {
						primaryPane,
						diffPane,
					})
				else
					body = primaryPane
				end

				return ui.col({ grow = 1, w = "full", h = "full", fill = "bg-base", clip = true }, {
					header,
					body,
				})
			end)
		end,
	})

	-- Helpers to find existing file/browser tabs without replacing preview tabs.
	local function findFileTab(sid: string): (string?, boolean)
		local stored = env.Layout:StoredPanels(sid)
		local bestInst: string? = nil
		local visibleInst: string? = nil
		for _, key in stored do
			if string.sub(key, 1, 5) == "file:" then
				local inst = string.sub(key, 6)
				if env.Layout:PanelState(key, sid) == "visible" then
					visibleInst = inst
				end
				-- Prefer an actual opened file (`//...`) over the transient `open` launcher.
				if bestInst == nil or (bestInst == "open" and inst ~= "open") then
					bestInst = inst
				end
			end
		end
		if visibleInst ~= nil then
			return visibleInst, true
		end
		return bestInst, false
	end

	-- Direct quick-access buttons in the session header (Git, Files, Browser).
	ctx:AddSlot({
		id = "quick-actions",
		at = "session.header",
		order = 20,
		render = function(view, props)
			local sid = props.sessionId
			if not sid or sid == "" then
				return nil
			end
			local gitVisible = env.Layout:PanelState("main", sid) == "visible"
			local fileInst, fileVisible = findFileTab(sid)
			local browserAvail = browser:Available()
			local browserSelected = if browserAvail then browser:Selected(sid) else nil

			local buttons: { UiNode } = {
				ui.iconButton({
					key = "quick-git",
					icon = "git-branch",
					label = env.I18n:T("header.git"),
					help = env.I18n:T("header.git"),
					keybind = "git-control.open",
					size = "small",
					variant = "ghost",
					pressed = gitVisible,
					onPress = view:Handler(function()
						if env.Layout:PanelState("main", sid) == "visible" then
							env.Layout:HidePanel("main", { sessionId = sid })
						else
							env.Layout:OpenPanel("main", { sessionId = sid, mode = "select" })
						end
					end),
				}),
				ui.iconButton({
					key = "quick-files",
					icon = "folder",
					label = env.I18n:T("header.files"),
					help = env.I18n:T("header.files"),
					keybind = "file.browse",
					size = "small",
					variant = "ghost",
					pressed = fileVisible,
					onPress = view:Handler(function()
						local curInst, isVis = findFileTab(sid)
						if isVis and curInst then
							env.Layout:HidePanel("file:main", { sessionId = sid, instance = curInst })
							return
						end
						local target = curInst or fileInst or "open"
						env.Layout:OpenPanel("file:main", { sessionId = sid, instance = target, mode = "select" })
					end),
				}),
			}

			if browserAvail then
				table.insert(
					buttons,
					ui.iconButton({
						key = "quick-browser",
						icon = "globe",
						label = env.I18n:T("header.browser"),
						help = env.I18n:T("header.browser"),
						keybind = "browser.open",
						size = "small",
						variant = "ghost",
						pressed = browserSelected ~= nil,
						onPress = view:Handler(function()
							local sel = browser:Selected(sid)
							if sel then
								env.Layout:HidePanel("browser:main", { sessionId = sid, instance = sel.Id })
								return
							end
							local active = browser:Active(sid)
							if active == nil then
								local tabs = browser:Tabs(sid)
								active = tabs[1]
							end
							if active then
								env.Layout:OpenPanel("browser:main", { sessionId = sid, instance = active.Id, mode = "select" })
							else
								browser:OpenAsync({ url = "about:blank", sessionId = sid, background = false })
							end
						end),
					})
				)
			end

			return ui.row({ align = "center", gap = 2 }, buttons)
		end,
	})

	-- Palette commands & shortcuts.
	ctx:AddCommand({
		id = "open",
		title = env.I18n:T("command.open"),
		group = "Git",
		keywords = "git graph branches commit diff",
		bind = "mod+alt+g",
		requiresSession = true,
		run = function()
			env.Layout:TogglePanel("main")
		end,
	})

	ctx:AddCommand({
		id = "fetch",
		title = env.I18n:T("command.fetch"),
		group = "Git",
		keywords = "git fetch remote",
		requiresSession = true,
		run = function()
			local dir = routedDirectory()
			if dir then
				actions.fetch(env, dir)
			end
		end,
	})

	ctx:AddCommand({
		id = "pull",
		title = env.I18n:T("command.pull"),
		group = "Git",
		keywords = "git pull",
		requiresSession = true,
		run = function()
			local dir = routedDirectory()
			if dir then
				actions.pull(env, dir, false)
			end
		end,
	})

	ctx:AddCommand({
		id = "push",
		title = env.I18n:T("command.push"),
		group = "Git",
		keywords = "git push remote",
		requiresSession = true,
		run = function()
			local dir = routedDirectory()
			if dir then
				actions.push(env, dir)
			end
		end,
	})

	ctx:AddCommand({
		id = "checkout",
		title = env.I18n:T("command.checkout"),
		group = "Git",
		keywords = "git checkout switch branch",
		requiresSession = true,
		run = function()
			local dir = routedDirectory()
			if dir then
				actions.checkoutPicker(env, dir)
			end
		end,
	})

	ctx.Disposing:Connect(function()
		state.dispose(env)
	end)
end)
