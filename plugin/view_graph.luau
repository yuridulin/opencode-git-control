--!strict
-- Commit Graph tab (VS Code Git Graph style): lane graph + ref badges + commit detail & files.

local ui = require("@opencode/ui")
local git = require("./git")
local graph = require("./graph")
local state = require("./state")
local actions = require("./actions")

local viewGraph = {}

local TOOLBAR = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	px = 8,
	py = 6,
	fill = "bg-weak",
	border = "border-weak",
	borderSides = { 0, 0, 1, 0 },
})

local ROW_BASE = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	h = graph.ROW_HEIGHT,
	pr = 8,
	pl = 4,
	hover = "surface-hover",
	press = "surface-press",
	cursor = "pointer",
})

local SUBJECT = table.freeze({
	size = 12,
	color = "text-strong",
	truncate = true,
	noWrap = true,
	grow = 1,
	shrink = true,
})

local META = table.freeze({
	size = 11,
	color = "text-weaker",
	noWrap = true,
})

local HASH_TEXT = table.freeze({
	size = 11,
	color = "text-weak",
	mono = true,
	noWrap = true,
})

local HEADER_TEXT = table.freeze({
	size = 10,
	weight = "medium",
	color = "text-weaker",
	noWrap = true,
})

-- Fixed column widths keep the author, relative date and hash from overlapping.
local AUTHOR_W = 118
local DATE_W = 104
local HASH_W = 64

local FILE_ROW = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	px = 10,
	py = 5,
	hover = "surface-hover",
	press = "surface-press",
	cursor = "pointer",
	hoverGroup = true,
})

local function refBadge(ref: git.RefBadge, laneHex: string): UiNode
	if ref.kind == "head" then
		return ui.box({
			px = 5,
			py = 1,
			radius = 4,
			fill = ui.hex(laneHex),
		}, {
			ui.text(ref.label, { size = 10, weight = "semibold", color = "text-on-accent", noWrap = true }),
		})
	elseif ref.kind == "local" then
		return ui.box({
			px = 5,
			py = 1,
			radius = 4,
			fill = ui.hex(`{laneHex}24`),
			border = ui.hex(`{laneHex}80`),
		}, {
			ui.text(ref.label, { size = 10, weight = "medium", color = "text-strong", noWrap = true }),
		})
	elseif ref.kind == "remote" then
		return ui.box({
			px = 5,
			py = 1,
			radius = 4,
			fill = "surface-2",
			border = "border-base",
		}, {
			ui.text(ref.label, { size = 10, color = "text-weak", noWrap = true }),
		})
	end
	return ui.box({
		px = 5,
		py = 1,
		radius = 4,
		fill = "status-warning-bg",
		border = "status-warning",
	}, {
		ui.text(ref.label, { size = 10, color = "status-warning", noWrap = true }),
	})
end

local function statusColor(status: string): Color
	if status == "added" then
		return "status-success"
	elseif status == "deleted" then
		return "status-danger"
	elseif status == "renamed" then
		return "status-info"
	end
	return "status-warning"
end

local function statusLetter(status: string): string
	if status == "added" then
		return "A"
	elseif status == "deleted" then
		return "D"
	elseif status == "renamed" then
		return "R"
	end
	return "M"
end

local function matchesFilter(commit: git.GitLogEntry, query: string): boolean
	if query == "" then
		return true
	end
	local q = string.lower(query)
	if string.find(string.lower(commit.subject), q, 1, true) then
		return true
	end
	if string.find(string.lower(commit.hash), q, 1, true) then
		return true
	end
	if string.find(string.lower(commit.author), q, 1, true) then
		return true
	end
	for _, r in commit.refs do
		if string.find(string.lower(r.label), q, 1, true) then
			return true
		end
	end
	return false
end

local function openCommitMenu(env: state.Env, dir: string, repo: state.RepoState, commit: git.GitLogEntry, x: number?, y: number?)
	local current = repo.branches.current or "HEAD"
	local checkoutTarget: string = commit.hash
	local checkoutLabel = env.I18n:T("menu.checkoutCommit")
	local isDetach = true
	for _, r in commit.refs do
		if r.kind == "local" then
			checkoutTarget = r.label
			checkoutLabel = env.I18n:T("menu.checkout") .. ` ({r.label})`
			isDetach = false
			break
		end
	end

	local items: { MenuEntry } = {
		{ id = "checkout", title = checkoutLabel, icon = "git-branch" },
		{ id = "new-branch", title = env.I18n:T("menu.createBranchHere"), icon = "plus" },
		{ kind = "separator" },
		{ id = "merge", title = env.I18n:T("menu.mergeInto", { current = current }), icon = "git-merge" },
		{ id = "cherry-pick", title = env.I18n:T("menu.cherryPick", { current = current }), icon = "git-commit" },
		{ kind = "separator" },
		{ id = "copy-hash", title = env.I18n:T("menu.copyHash"), detail = commit.short, icon = "copy" },
		{ id = "copy-subject", title = env.I18n:T("menu.copySubject"), icon = "copy" },
	}

	local picked = env.Menu:OpenAsync({
		x = x,
		y = y,
		items = items,
		minWidth = 220,
	})
	if picked == "checkout" then
		actions.checkout(env, dir, checkoutTarget, if isDetach then { detach = true } else nil)
	elseif picked == "new-branch" then
		actions.createBranch(env, dir, commit.short)
	elseif picked == "merge" then
		actions.merge(env, dir, commit.hash, false)
	elseif picked == "cherry-pick" then
		actions.cherryPick(env, dir, commit)
	elseif picked == "copy-hash" then
		actions.copyText(env, commit.hash)
	elseif picked == "copy-subject" then
		actions.copyText(env, commit.subject)
	end
end

local function renderCommitDetails(view: View, env: state.Env, sessionId: string, dir: string, repo: state.RepoState): UiNode
	if repo.loadingCommit and repo.shownCommit == nil then
		return ui.col({ grow = 1, center = true, fill = "bg-weak" }, {
			ui.loader(),
		})
	end
	local shown = repo.shownCommit
	if shown == nil then
		return ui.col({ grow = 1, center = true, fill = "bg-weak" }, {
			ui.text(env.I18n:T("empty.selectCommit"), { size = 12, color = "text-weaker" }),
		})
	end

	local fileNodes: { UiNode } = {}
	for _, f in shown.files do
		local fileKey = `commit:{shown.hash}:{f.path}`
		local selected = repo.selectedFileKey == fileKey
		local name, parent = state.splitPath(f.path)
		local statParts: { UiNode } = {}
		if f.additions == nil and f.deletions == nil then
			table.insert(statParts, ui.text("bin", { size = 10, color = "text-weaker", mono = true }))
		else
			if f.additions and f.additions > 0 then
				table.insert(statParts, ui.text(`+{f.additions}`, { size = 11, color = "status-success", mono = true, tabular = true }))
			end
			if f.deletions and f.deletions > 0 then
				table.insert(statParts, ui.text(`-{f.deletions}`, { size = 11, color = "status-danger", mono = true, tabular = true }))
			end
		end

		table.insert(
			fileNodes,
			ui.frame(FILE_ROW, {
				key = fileKey,
				selected = selected,
				onPress = view:Handler(function()
					actions.openCommitFileDiff(env, dir, shown, f)
				end),
				onContextMenu = view:Handler(function(ev)
					local picked = env.Menu:OpenAsync({
						x = ev.x,
						y = ev.y,
						items = {
							{ id = "diff", title = env.I18n:T("menu.viewDiff"), icon = "split" },
							{ id = "open", title = env.I18n:T("menu.openFile"), icon = "open-file" },
							{ id = "copy", title = env.I18n:T("menu.copyPath"), icon = "copy" },
						},
					})
					if picked == "diff" then
						actions.openCommitFileDiff(env, dir, shown, f)
					elseif picked == "open" then
						env.Workspace:OpenFile(sessionId, f.path)
					elseif picked == "copy" then
						actions.copyText(env, f.path)
					end
				end),
			}, {
				ui.text(statusLetter(f.kind), {
					size = 11,
					weight = "semibold",
					color = statusColor(f.kind),
					mono = true,
					w = 14,
				}),
				ui.icon(`file:{name}`, { size = 14 }),
				ui.row({ grow = 1, shrink = true, gap = 5, align = "center" }, {
					ui.text(name, { size = 12, color = "text-strong", truncate = true, noWrap = true }),
					if parent ~= ""
						then ui.text(parent, { size = 11, color = "text-weaker", truncate = true, noWrap = true })
						else ui.spacer({ w = 0 }),
				}),
				ui.row({ gap = 4, align = "center" }, statParts),
			})
		)
	end

	local dateStr = if shown.authorMs > 0 then env.I18n:Date(shown.authorMs, "monthDayYear") else ""
	local metaChildren: { UiNode } = {
		ui.row({ align = "center", gap = 6 }, {
			ui.text(shown.subject, { size = 13, weight = "semibold", color = "text-strong", grow = 1, shrink = true, selectable = true }),
			ui.iconButton({
				icon = "copy",
				label = env.I18n:T("menu.copyHash"),
				help = `{env.I18n:T("menu.copyHash")} ({shown.short})`,
				size = "small",
				onPress = view:Handler(function()
					actions.copyText(env, shown.hash)
				end),
			}),
		}),
		ui.row({ align = "center", gap = 8, wrap = true }, {
			ui.text(shown.short, { size = 11, mono = true, color = "text-interactive", selectable = true }),
			ui.text(shown.author, { size = 11, color = "text-weak" }),
			if dateStr ~= "" then ui.text(dateStr, { size = 11, color = "text-weaker" }) else ui.spacer({ w = 0 }),
			if #shown.parents > 0
				then ui.text(`{env.I18n:T("graph.parents")}: {#shown.parents}`, { size = 11, color = "text-weaker" })
				else ui.spacer({ w = 0 }),
		}),
	}
	if shown.body ~= "" then
		table.insert(
			metaChildren,
			ui.text(shown.body, { size = 11, color = "text-weak", wrap = true, selectable = true, mt = 2 })
		)
	end

	return ui.col({ grow = 1, w = "full", h = "full", fill = "bg-weak", clip = true }, {
		ui.frame({
			direction = "col",
			gap = 4,
			px = 10,
			py = 8,
			border = "border-weak",
			borderSides = { 0, 0, 1, 0 },
		}, metaChildren),
		ui.row({ align = "center", px = 10, py = 5, gap = 6 }, {
			ui.text(env.I18n:T("graph.files", { count = #shown.files }), { size = 11, weight = "semibold", color = "text-weak" }),
			ui.spacer({ grow = 1 }),
			if repo.loadingCommit then ui.loader({ w = 12, h = 12 }) else ui.spacer({ w = 0 }),
		}),
		ui.col({ grow = 1, scrollY = true, pb = 8 }, fileNodes),
	})
end

function viewGraph.render(view: View, env: state.Env, sessionId: string, dir: string, repo: state.RepoState, width: number): UiNode
	local scope: state.GraphScope = env.GraphScopeStore:Get()
	local filterText = env.FilterEditor:Text()
	local isDark = env.Theme:IsDark()
	local palette = graph.palette(isDark)
	local graphW = graph.width(repo.layout.maxLanes)
	local compact = width < 420

	-- Filter commits while keeping indices into original repo.commits/layout when unfiltered.
	local filtered: { { commit: git.GitLogEntry, origIdx: number } } = {}
	for i, c in repo.commits do
		if matchesFilter(c, filterText) then
			table.insert(filtered, { commit = c, origIdx = i })
		end
	end

	local toolbar = ui.frame(TOOLBAR, {
		ui.field({
			editor = env.FilterEditor,
			placeholder = env.I18n:T("graph.search"),
			size = "small",
			clearable = filterText ~= "",
			grow = 1,
		}),
		ui.button({
			text = env.I18n:T("graph.scopeAll"),
			size = "small",
			variant = if scope == "all" then "neutral" else "ghost",
			pressed = scope == "all",
			onPress = view:Handler(function()
				if env.GraphScopeStore:Get() ~= "all" then
					env.GraphScopeStore:Set("all")
					actions.refresh(env, dir, false)
				end
			end),
		}),
		ui.button({
			text = env.I18n:T("graph.scopeCurrent"),
			size = "small",
			variant = if scope == "current" then "neutral" else "ghost",
			pressed = scope == "current",
			onPress = view:Handler(function()
				if env.GraphScopeStore:Get() ~= "current" then
					env.GraphScopeStore:Set("current")
					actions.refresh(env, dir, false)
				end
			end),
		}),
	})

	local showGraph = filterText == ""

	local listArea: UiNode
	if #filtered == 0 then
		listArea = ui.col({ grow = 1, center = true, pad = 16 }, {
			ui.text(env.I18n:T("empty.noCommits"), { size = 12, color = "text-weaker" }),
		})
	else
		local rowNodes = ui.each(
			filtered,
			function(item)
				return item.commit.hash
			end,
			function(item)
				local imgStatus = ""
				if showGraph then
					local img = state.rowSvgImage(env, repo, item.origIdx, isDark)
					if img then
						imgStatus = env.Images:State(img).status
					end
				end
				local sel = if repo.selectedHash == item.commit.hash then "1" else "0"
				return `{repo.graphVersion}:{if isDark then "d" else "l"}:{sel}:{if compact then "c" else "w"}:{if showGraph then "g" else "n"}:{imgStatus}`
			end,
			function(item)
				local c = item.commit
				local rowLayout = repo.layout.rows[item.origIdx]
				local colorIdx = if rowLayout then rowLayout.color else 1
				local laneHex = palette[((colorIdx - 1) % #palette) + 1]
				local isSelected = repo.selectedHash == c.hash

				local rowChildren: { UiNode } = {}
				if showGraph then
					local img = state.rowSvgImage(env, repo, item.origIdx, isDark)
					if img then
						table.insert(rowChildren, ui.image({ image = img, w = graphW, h = graph.ROW_HEIGHT }))
					else
						table.insert(rowChildren, ui.spacer({ w = graphW, h = graph.ROW_HEIGHT }))
					end
				end

				if #c.refs > 0 then
					local refNodes: { UiNode } = {}
					for ri = 1, math.min(#c.refs, 4) do
						table.insert(refNodes, refBadge(c.refs[ri], laneHex))
					end
					table.insert(
						rowChildren,
						ui.row({ gap = 4, align = "center", shrink = true, maxW = 260, clip = true }, refNodes)
					)
				end

				table.insert(rowChildren, ui.text(c.subject, SUBJECT))

				if not compact then
					table.insert(
						rowChildren,
						ui.text(c.author, META, { w = AUTHOR_W, truncate = true })
					)
					table.insert(
						rowChildren,
						ui.text(state.formatRelativeDate(env, c.timestampMs), META, {
							w = DATE_W,
							textAlign = "end",
							truncate = true,
						})
					)
				end
				table.insert(rowChildren, ui.text(c.short, HASH_TEXT, { w = HASH_W, textAlign = "end" }))

				return ui.frame(ROW_BASE, {
					key = `commit:{c.hash}`,
					selected = isSelected,
					onPress = view:Handler(function()
						actions.loadCommit(env, dir, c.hash)
					end),
					onContextMenu = view:Handler(function(ev)
						openCommitMenu(env, dir, repo, c, ev.x, ev.y)
					end),
				}, rowChildren)
			end
		)

		local headerCells: { UiNode } = {}
		if showGraph then
			table.insert(headerCells, ui.text(env.I18n:T("graph.columns.graph"), HEADER_TEXT, { w = graphW, truncate = true }))
		end
		table.insert(
			headerCells,
			ui.text(env.I18n:T("graph.columns.message"), HEADER_TEXT, { grow = 1, shrink = true, truncate = true })
		)
		if not compact then
			table.insert(
				headerCells,
				ui.text(env.I18n:T("graph.columns.author"), HEADER_TEXT, { w = AUTHOR_W, truncate = true })
			)
			table.insert(
				headerCells,
				ui.text(env.I18n:T("graph.columns.date"), HEADER_TEXT, { w = DATE_W, textAlign = "end", truncate = true })
			)
		end
		table.insert(
			headerCells,
			ui.text(env.I18n:T("graph.columns.hash"), HEADER_TEXT, { w = HASH_W, textAlign = "end", truncate = true })
		)

		local listChildren: { UiNode } = {
			ui.frame({
				direction = "row",
				align = "center",
				gap = 6,
				pl = 4,
				pr = 8,
				py = 4,
				fill = "bg-weak",
				border = "border-weak",
				borderSides = { 0, 0, 1, 0 },
			}, headerCells),
			ui.col({ grow = 1, w = "full", scrollY = true }, rowNodes),
		}

		if repo.hasMore and filterText == "" then
			table.insert(
				listChildren,
				ui.frame({
					direction = "row",
					center = true,
					py = 6,
					border = "border-weak",
					borderSides = { 1, 0, 0, 0 },
					fill = "bg-weak",
				}, {
					ui.button({
						text = env.I18n:T("graph.loadMore"),
						size = "small",
						variant = "ghost",
						loading = repo.loading,
						onPress = view:Handler(function()
							actions.loadMore(env, dir)
						end),
					}),
				})
			)
		end

		listArea = ui.col({ grow = 1, w = "full", h = "full", clip = true }, listChildren)
	end

	local topPane = ui.col({ grow = 1, w = "full", h = "full", clip = true }, {
		toolbar,
		listArea,
	})

	if repo.selectedHash == nil then
		return topPane
	end

	local splitSize = env.GraphSplitStore:Get()
	return ui.splitPane({
		dir = "vertical",
		size = splitSize,
		minSize = 140,
		grow = 1,
		w = "full",
		h = "full",
		onResize = view:Handler(function(ev)
			if ev.size then
				env.GraphSplitStore:Set(math.floor(ev.size))
			end
		end),
	}, {
		topPane,
		renderCommitDetails(view, env, sessionId, dir, repo),
	})
end

return viewGraph
