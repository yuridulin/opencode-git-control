--!strict
-- Changes tab: merge conflict banner, commit composer, Conflicts / Staged / Unstaged groups.

local ui = require("@opencode/ui")
local git = require("./git")
local state = require("./state")
local actions = require("./actions")

local viewChanges = {}

local SECTION_HEADER = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	px = 10,
	py = 5,
	fill = "bg-weak",
	border = "border-weak",
	borderSides = { 1, 0, 1, 0 },
})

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

local function statusColor(code: string): Color
	if code == "A" or code == "?" then
		return "status-success"
	elseif code == "D" then
		return "status-danger"
	elseif code == "U" then
		return "status-danger"
	elseif code == "R" then
		return "status-info"
	end
	return "status-warning"
end

local function renderFileRow(
	view: View,
	env: state.Env,
	sessionId: string,
	dir: string,
	repo: state.RepoState,
	change: git.GitChange,
	group: "conflict" | "staged" | "unstaged"
): UiNode
	local isStaged = group == "staged"
	local fileKey = `work:{if isStaged then "idx" else "wt"}:{change.path}`
	local selected = repo.selectedFileKey == fileKey
	local name, parent = state.splitPath(change.path)
	local badgeCode = if group == "conflict"
		then "U"
		elseif isStaged then change.index
		elseif change.kind == "untracked" then "?"
		else change.worktree

	local rowActions: { UiNode } = {}
	if isStaged then
		table.insert(
			rowActions,
			ui.iconButton({
				icon = "minus",
				label = env.I18n:T("changes.unstage"),
				help = env.I18n:T("changes.unstage"),
				size = "small",
				disabled = repo.busy,
				onPress = view:Handler(function()
					actions.unstage(env, dir, { change.path })
				end),
			})
		)
	else
		table.insert(
			rowActions,
			ui.iconButton({
				icon = "plus",
				label = env.I18n:T("changes.stage"),
				help = env.I18n:T("changes.stage"),
				size = "small",
				disabled = repo.busy,
				onPress = view:Handler(function()
					actions.stage(env, dir, { change.path })
				end),
			})
		)
		if group == "unstaged" then
			table.insert(
				rowActions,
				ui.iconButton({
					icon = "close",
					label = env.I18n:T("changes.discard"),
					help = env.I18n:T("changes.discard"),
					size = "small",
					color = "status-danger",
					disabled = repo.busy,
					onPress = view:Handler(function()
						actions.discard(env, dir, change)
					end),
				})
			)
		end
	end

	return ui.frame(FILE_ROW, {
		key = `{group}:{change.path}`,
		selected = selected,
		onPress = view:Handler(function()
			actions.openWorkingFileDiff(env, dir, change, isStaged)
		end),
		onContextMenu = view:Handler(function(ev)
			local items: { MenuEntry } = {
				{ id = "diff", title = env.I18n:T("menu.viewDiff"), icon = "split" },
				{ id = "open", title = env.I18n:T("menu.openFile"), icon = "open-file" },
				{ kind = "separator" },
			}
			if isStaged then
				table.insert(items, { id = "unstage", title = env.I18n:T("changes.unstage"), icon = "minus" })
			else
				table.insert(items, { id = "stage", title = env.I18n:T("changes.stage"), icon = "plus" })
				if group == "unstaged" then
					table.insert(items, { id = "discard", title = env.I18n:T("changes.discard"), danger = true, icon = "close" })
				end
			end
			table.insert(items, { kind = "separator" })
			table.insert(items, { id = "copy", title = env.I18n:T("menu.copyPath"), icon = "copy" })

			local picked = env.Menu:OpenAsync({
				x = ev.x,
				y = ev.y,
				items = items,
			})
			if picked == "diff" then
				actions.openWorkingFileDiff(env, dir, change, isStaged)
			elseif picked == "open" then
				env.Workspace:OpenFile(sessionId, change.path)
			elseif picked == "stage" then
				actions.stage(env, dir, { change.path })
			elseif picked == "unstage" then
				actions.unstage(env, dir, { change.path })
			elseif picked == "discard" then
				actions.discard(env, dir, change)
			elseif picked == "copy" then
				actions.copyText(env, change.path)
			end
		end),
	}, {
		ui.text(badgeCode, {
			size = 11,
			weight = "semibold",
			color = statusColor(badgeCode),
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
		ui.row({ gap = 2, align = "center", revealOnHover = true }, rowActions),
	})
end

function viewChanges.render(view: View, env: state.Env, sessionId: string, dir: string, repo: state.RepoState): UiNode
	local conflicts: { git.GitChange } = {}
	local staged: { git.GitChange } = {}
	local unstaged: { git.GitChange } = {}

	for _, c in repo.status.changes do
		if c.kind == "unmerged" then
			table.insert(conflicts, c)
		elseif c.kind == "untracked" then
			table.insert(unstaged, c)
		else
			if c.index ~= "." and c.index ~= " " and c.index ~= "?" then
				table.insert(staged, c)
			end
			if c.worktree ~= "." and c.worktree ~= " " then
				table.insert(unstaged, c)
			end
		end
	end

	local topBlocks: { UiNode } = {}

	-- Merge conflict banner.
	if repo.status.merging or #conflicts > 0 then
		table.insert(
			topBlocks,
			ui.frame({
				direction = "row",
				align = "center",
				gap = 8,
				px = 10,
				py = 8,
				fill = "status-danger-bg",
				border = "status-danger",
				borderSides = { 0, 0, 1, 0 },
			}, {
				ui.icon("git-merge", { size = 15, color = "status-danger-strong" }),
				ui.col({ grow = 1, shrink = true, gap = 2 }, {
					ui.text(env.I18n:T("changes.mergeInProgress"), {
						size = 12,
						weight = "semibold",
						color = "status-danger-strong",
					}),
					ui.text(env.I18n:T("changes.mergeHint"), { size = 11, color = "text-weak", wrap = true }),
				}),
				ui.button({
					text = env.I18n:T("changes.abortMerge"),
					size = "small",
					variant = "danger",
					disabled = repo.busy,
					onPress = view:Handler(function()
						actions.abortMerge(env, dir)
					end),
				}),
			})
		)
	end

	-- Commit composer.
	local msgEmpty = string.match(env.CommitEditor:Text(), "^%s*$") ~= nil
	local canCommit = (not repo.busy) and (not msgEmpty) and (#conflicts == 0) and (#staged > 0 or repo.amend)

	table.insert(
		topBlocks,
		ui.frame({
			direction = "col",
			gap = 8,
			pad = 10,
			fill = "bg-weak",
			border = "border-weak",
			borderSides = { 0, 0, 1, 0 },
		}, {
			ui.field({
				editor = env.CommitEditor,
				placeholder = env.I18n:T("changes.commitPlaceholder"),
				multiline = true,
				minH = 54,
				maxH = 140,
				onSubmit = view:Handler(function()
					if canCommit then
						actions.commit(env, dir)
					end
				end),
			}),
			ui.row({ align = "center", gap = 8 }, {
				ui.checkbox({
					text = env.I18n:T("changes.amend"),
					checked = repo.amend,
					disabled = repo.busy,
					onChange = view:Handler(function(ev)
						repo.amend = ev.checked == true
						state.notify(env)
					end),
				}),
				ui.spacer({ grow = 1 }),
				ui.button({
					text = env.I18n:T("changes.commit"),
					icon = "git-commit",
					size = "small",
					variant = "primary",
					disabled = not canCommit,
					loading = repo.busyLabel == "commit",
					onPress = view:Handler(function()
						actions.commit(env, dir)
					end),
				}),
			}),
		})
	)

	-- Change lists.
	local listNodes: { UiNode } = {}

	if #conflicts > 0 then
		table.insert(
			listNodes,
			ui.frame(SECTION_HEADER, {
				ui.text(env.I18n:T("changes.conflicts"), { size = 11, weight = "semibold", color = "status-danger" }),
				ui.badge({ text = tostring(#conflicts) }),
				ui.spacer({ grow = 1 }),
			})
		)
		for _, c in conflicts do
			table.insert(listNodes, renderFileRow(view, env, sessionId, dir, repo, c, "conflict"))
		end
	end

	if #staged > 0 then
		table.insert(
			listNodes,
			ui.frame(SECTION_HEADER, {
				ui.text(env.I18n:T("changes.staged"), { size = 11, weight = "semibold", color = "status-success" }),
				ui.badge({ text = tostring(#staged) }),
				ui.spacer({ grow = 1 }),
				ui.button({
					text = env.I18n:T("changes.unstageAll"),
					size = "small",
					variant = "ghost",
					disabled = repo.busy,
					onPress = view:Handler(function()
						actions.unstage(env, dir, nil)
					end),
				}),
			})
		)
		for _, c in staged do
			table.insert(listNodes, renderFileRow(view, env, sessionId, dir, repo, c, "staged"))
		end
	end

	if #unstaged > 0 then
		table.insert(
			listNodes,
			ui.frame(SECTION_HEADER, {
				ui.text(env.I18n:T("changes.unstaged"), { size = 11, weight = "semibold", color = "text-weak" }),
				ui.badge({ text = tostring(#unstaged) }),
				ui.spacer({ grow = 1 }),
				ui.button({
					text = env.I18n:T("changes.stageAll"),
					size = "small",
					variant = "ghost",
					disabled = repo.busy,
					onPress = view:Handler(function()
						actions.stage(env, dir, nil)
					end),
				}),
			})
		)
		for _, c in unstaged do
			table.insert(listNodes, renderFileRow(view, env, sessionId, dir, repo, c, "unstaged"))
		end
	end

	local body: UiNode
	if #listNodes == 0 then
		body = ui.col({ grow = 1, center = true, pad = 20 }, {
			ui.text(env.I18n:T("empty.cleanTree"), { size = 12, color = "text-weaker" }),
		})
	else
		body = ui.col({ grow = 1, scrollY = true, pb = 12 }, listNodes)
	end

	table.insert(topBlocks, body)
	return ui.col({ grow = 1, w = "full", h = "full", clip = true }, topBlocks)
end

return viewChanges
