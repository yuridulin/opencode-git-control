--!strict
-- Changes tab: merge conflict banner, commit composer, Conflicts / Staged / Unstaged groups.
-- Each group can be shown flat or as a folder tree; every file has a stage/unstage checkbox.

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

local DIR_ROW = table.freeze({
	direction = "row",
	align = "center",
	gap = 5,
	px = 10,
	py = 5,
	hover = "surface-hover",
	press = "surface-press",
	cursor = "pointer",
	hoverGroup = true,
})

local TREE_INDENT = 14

type ChangeDir = {
	name: string,
	path: string,
	dirs: { [string]: ChangeDir },
	dirOrder: { string },
	files: { git.GitChange },
	count: number,
}

local function fileName(path: string): string
	local name = state.splitPath(path)
	return name
end

local function newDir(name: string, path: string): ChangeDir
	return {
		name = name,
		path = path,
		dirs = {},
		dirOrder = {},
		files = {},
		count = 0,
	}
end

local function sortTree(node: ChangeDir)
	table.sort(node.dirOrder, function(a, b)
		return string.lower(a) < string.lower(b)
	end)
	table.sort(node.files, function(a, b)
		local an = fileName(a.path)
		local bn = fileName(b.path)
		if string.lower(an) ~= string.lower(bn) then
			return string.lower(an) < string.lower(bn)
		end
		return a.path < b.path
	end)
	for _, child in node.dirs do
		sortTree(child)
	end
end

local function buildTree(changes: { git.GitChange }): ChangeDir
	local root = newDir("", "")
	for _, change in changes do
		local parts: { string } = {}
		for part in string.gmatch(change.path, "[^/]+") do
			table.insert(parts, part)
		end
		if #parts > 0 then
			local node = root
			local acc = ""
			for i = 1, #parts - 1 do
				local seg = parts[i]
				acc = if acc == "" then seg else `{acc}/{seg}`
				local child = node.dirs[seg]
				if child == nil then
					child = newDir(seg, acc)
					node.dirs[seg] = child
					table.insert(node.dirOrder, seg)
				end
				node = child
				node.count += 1
			end
			table.insert(node.files, change)
		end
	end
	sortTree(root)
	return root
end

local function collectFiles(node: ChangeDir, out: { git.GitChange })
	for _, change in node.files do
		table.insert(out, change)
	end
	for _, name in node.dirOrder do
		collectFiles(node.dirs[name], out)
	end
end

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

local function renderStageCheckbox(
	view: View,
	env: state.Env,
	dir: string,
	repo: state.RepoState,
	change: git.GitChange,
	staged: boolean
): UiNode
	local title = env.I18n:T(if staged then "changes.unstage" else "changes.stage")
	return ui.checkbox({
		text = "",
		checked = staged,
		label = title,
		help = title,
		disabled = repo.busy,
		onChange = view:Handler(function(ev)
			if ev.checked == true then
				actions.stage(env, dir, { change.path })
			else
				actions.unstage(env, dir, { change.path })
			end
		end),
	})
end

local function renderFileRow(
	view: View,
	env: state.Env,
	sessionId: string,
	dir: string,
	repo: state.RepoState,
	change: git.GitChange,
	group: "conflict" | "staged" | "unstaged",
	depth: number,
	showParent: boolean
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

	return ui.frame(FILE_ROW, {
		key = `{group}:{change.path}`,
		selected = selected,
		pl = 10 + depth * TREE_INDENT,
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
		renderStageCheckbox(view, env, dir, repo, change, isStaged),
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
			if showParent and parent ~= ""
				then ui.text(parent, { size = 11, color = "text-weaker", truncate = true, noWrap = true })
				else ui.spacer({ w = 0 }),
		}),
		ui.row({ gap = 2, align = "center", revealOnHover = true }, rowActions),
	})
end

local function renderDirRow(
	view: View,
	env: state.Env,
	dir: string,
	repo: state.RepoState,
	node: ChangeDir,
	group: "conflict" | "staged" | "unstaged",
	depth: number
): UiNode
	local key = `{group}:{node.path}`
	local collapsed = repo.collapsedDirs[key] == true
	local isStaged = group == "staged"

	return ui.frame(DIR_ROW, {
		key = `dir:{key}`,
		pl = 10 + depth * TREE_INDENT,
		onPress = view:Handler(function()
			repo.collapsedDirs[key] = not collapsed
			state.notify(env)
		end),
	}, {
		ui.icon(if collapsed then "chevron-right" else "chevron-down", { size = 13, color = "icon-weak" }),
		ui.icon("folder", { size = 14, color = "icon-weak" }),
		ui.text(node.name, { size = 12, weight = "medium", color = "text-strong", truncate = true, noWrap = true }),
		ui.badge({ text = tostring(node.count) }),
		ui.spacer({ grow = 1 }),
		ui.iconButton({
			icon = if isStaged then "minus" else "plus",
			label = env.I18n:T(if isStaged then "changes.unstage" else "changes.stage"),
			help = env.I18n:T(if isStaged then "changes.unstage" else "changes.stage"),
			size = "small",
			disabled = repo.busy or node.count == 0,
			onPress = view:Handler(function()
				local paths: { string } = {}
				local files: { git.GitChange } = {}
				collectFiles(node, files)
				for _, change in files do
					table.insert(paths, change.path)
				end
				if isStaged then
					actions.unstage(env, dir, paths)
				else
					actions.stage(env, dir, paths)
				end
			end),
		}),
	})
end

local function renderTreeRows(
	view: View,
	env: state.Env,
	sessionId: string,
	dir: string,
	repo: state.RepoState,
	node: ChangeDir,
	group: "conflict" | "staged" | "unstaged",
	depth: number,
	out: { UiNode }
)
	for _, name in node.dirOrder do
		local child = node.dirs[name]
		table.insert(out, renderDirRow(view, env, dir, repo, child, group, depth))
		if repo.collapsedDirs[`{group}:{child.path}`] ~= true then
			renderTreeRows(view, env, sessionId, dir, repo, child, group, depth + 1, out)
		end
	end
	for _, change in node.files do
		table.insert(out, renderFileRow(view, env, sessionId, dir, repo, change, group, depth, false))
	end
end

local function renderGroupRows(
	view: View,
	env: state.Env,
	sessionId: string,
	dir: string,
	repo: state.RepoState,
	changes: { git.GitChange },
	group: "conflict" | "staged" | "unstaged"
): { UiNode }
	local out: { UiNode } = {}
	if env.ChangesTreeStore:Get() then
		local root = buildTree(changes)
		renderTreeRows(view, env, sessionId, dir, repo, root, group, 0, out)
	else
		for _, change in changes do
			table.insert(out, renderFileRow(view, env, sessionId, dir, repo, change, group, 0, true))
		end
	end
	return out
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

	local total = #repo.status.changes
	local treeView = env.ChangesTreeStore:Get()
	if total > 0 then
		table.insert(
			topBlocks,
			ui.frame({
				direction = "row",
				align = "center",
				gap = 6,
				px = 10,
				py = 5,
				fill = "bg-base",
				border = "border-weak",
				borderSides = { 0, 0, 1, 0 },
			}, {
				ui.text(env.I18n:T("changes.title"), { size = 11, weight = "semibold", color = "text-weak" }),
				ui.badge({ text = tostring(total) }),
				ui.spacer({ grow = 1 }),
				ui.iconButton({
					icon = "tree",
					label = env.I18n:T("changes.treeView"),
					help = env.I18n:T("changes.treeView"),
					size = "small",
					variant = if treeView then "neutral" else "ghost",
					pressed = treeView,
					onPress = view:Handler(function()
						if env.ChangesTreeStore:Get() ~= true then
							env.ChangesTreeStore:Set(true)
							state.notify(env)
						end
					end),
				}),
				ui.iconButton({
					icon = "list",
					label = env.I18n:T("changes.flatView"),
					help = env.I18n:T("changes.flatView"),
					size = "small",
					variant = if treeView then "ghost" else "neutral",
					pressed = not treeView,
					onPress = view:Handler(function()
						if env.ChangesTreeStore:Get() ~= false then
							env.ChangesTreeStore:Set(false)
							state.notify(env)
						end
					end),
				}),
			})
		)
	end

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
		for _, node in renderGroupRows(view, env, sessionId, dir, repo, conflicts, "conflict") do
			table.insert(listNodes, node)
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
		for _, node in renderGroupRows(view, env, sessionId, dir, repo, staged, "staged") do
			table.insert(listNodes, node)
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
		for _, node in renderGroupRows(view, env, sessionId, dir, repo, unstaged, "unstaged") do
			table.insert(listNodes, node)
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
