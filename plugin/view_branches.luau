--!strict
-- Branches tab (SmartGit style): Local branches, per-remote Remote branches, checkout/merge/pull/push.

local ui = require("@opencode/ui")
local git = require("./git")
local state = require("./state")
local actions = require("./actions")

local viewBranches = {}

local TOOLBAR = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	px = 10,
	py = 6,
	fill = "bg-weak",
	border = "border-weak",
	borderSides = { 0, 0, 1, 0 },
})

local GROUP_HEADER = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	px = 10,
	py = 6,
	fill = "bg-weak",
	hover = "surface-hover",
	border = "border-weak",
	borderSides = { 0, 0, 1, 0 },
	cursor = "pointer",
})

local BRANCH_ROW = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	px = 12,
	py = 5,
	hover = "surface-hover",
	press = "surface-press",
	cursor = "pointer",
	hoverGroup = true,
})

local function openLocalBranchMenu(
	env: state.Env,
	dir: string,
	repo: state.RepoState,
	branch: git.GitLocalBranch,
	spec: { anchorKey: string?, x: number?, y: number? }
)
	local current = repo.branches.current or "HEAD"
	local items: { MenuEntry } = {}
	if not branch.current then
		table.insert(items, { id = "checkout", title = env.I18n:T("menu.checkout"), icon = "git-branch" })
		local upstream = branch.upstream
		if upstream then
			table.insert(items, {
				id = "pull-incoming",
				title = env.I18n:T("menu.pullIncoming", { upstream = upstream }),
				detail = if branch.behind > 0 then `↓{branch.behind}` else nil,
				icon = "pull",
			})
		end
		table.insert(items, { id = "merge", title = env.I18n:T("menu.mergeInto", { current = current }), icon = "git-merge" })
		table.insert(items, { id = "merge-ff", title = env.I18n:T("menu.mergeFfInto", { current = current }), icon = "git-merge" })
		table.insert(items, { kind = "separator" })
	end
	table.insert(items, { id = "push", title = env.I18n:T("menu.pushBranch"), icon = "push" })
	table.insert(items, { id = "new-branch", title = env.I18n:T("menu.newBranchFrom"), icon = "plus" })
	table.insert(items, { kind = "separator" })
	table.insert(items, { id = "rename", title = env.I18n:T("menu.rename"), icon = "git-branch" })
	if not branch.current then
		table.insert(items, { id = "delete", title = env.I18n:T("menu.delete"), danger = true, icon = "close" })
		table.insert(items, { id = "delete-force", title = env.I18n:T("menu.deleteForce"), danger = true, icon = "close" })
	end
	table.insert(items, { kind = "separator" })
	table.insert(items, { id = "copy", title = env.I18n:T("menu.copyName"), icon = "copy" })

	local picked = env.Menu:OpenAsync({
		anchorKey = spec.anchorKey,
		x = spec.x,
		y = spec.y,
		items = items,
		minWidth = 220,
	})
	if picked == "checkout" then
		actions.checkout(env, dir, branch.name)
	elseif picked == "pull-incoming" then
		actions.updateBranchFromUpstream(env, dir, branch.name, branch.upstream)
	elseif picked == "merge" then
		actions.merge(env, dir, branch.name, false)
	elseif picked == "merge-ff" then
		actions.merge(env, dir, branch.name, true)
	elseif picked == "push" then
		actions.push(env, dir, branch.name)
	elseif picked == "new-branch" then
		actions.createBranch(env, dir, branch.name)
	elseif picked == "rename" then
		actions.renameBranch(env, dir, branch.name)
	elseif picked == "delete" then
		actions.deleteBranch(env, dir, branch.name, false)
	elseif picked == "delete-force" then
		actions.deleteBranch(env, dir, branch.name, true)
	elseif picked == "copy" then
		actions.copyText(env, branch.name)
	end
end

local function openRemoteBranchMenu(
	env: state.Env,
	dir: string,
	repo: state.RepoState,
	branch: git.GitRemoteBranch,
	spec: { anchorKey: string?, x: number?, y: number? }
)
	local current = repo.branches.current or "HEAD"
	local items: { MenuEntry } = {
		{ id = "checkout", title = env.I18n:T("menu.checkoutRemote"), icon = "git-branch" },
		{ id = "pull-from", title = env.I18n:T("menu.pullFromBranch", { current = current }), icon = "pull" },
		{ kind = "separator" },
		{ id = "merge", title = env.I18n:T("menu.mergeInto", { current = current }), icon = "git-merge" },
		{ id = "merge-ff", title = env.I18n:T("menu.mergeFfInto", { current = current }), icon = "git-merge" },
		{ id = "new-branch", title = env.I18n:T("menu.newBranchFrom"), icon = "plus" },
		{ kind = "separator" },
		{ id = "copy", title = env.I18n:T("menu.copyName"), icon = "copy" },
	}

	local picked = env.Menu:OpenAsync({
		anchorKey = spec.anchorKey,
		x = spec.x,
		y = spec.y,
		items = items,
		minWidth = 230,
	})
	if picked == "checkout" then
		actions.checkout(env, dir, branch.ref)
	elseif picked == "pull-from" then
		actions.pullFromRemoteBranch(env, dir, branch)
	elseif picked == "merge" then
		actions.merge(env, dir, branch.ref, false)
	elseif picked == "merge-ff" then
		actions.merge(env, dir, branch.ref, true)
	elseif picked == "new-branch" then
		actions.createBranch(env, dir, branch.ref)
	elseif picked == "copy" then
		actions.copyText(env, branch.ref)
	end
end

function viewBranches.render(view: View, env: state.Env, dir: string, repo: state.RepoState): UiNode
	local branches = repo.branches
	local sections: { UiNode } = {}

	-- Local branches group.
	local localsExpanded = repo.expandedGroups["locals"] ~= false
	table.insert(
		sections,
		ui.frame(GROUP_HEADER, {
			key = "grp:locals",
			onPress = view:Handler(function()
				repo.expandedGroups["locals"] = not localsExpanded
				state.notify(env)
			end),
		}, {
			ui.icon(if localsExpanded then "chevron-down" else "chevron-right", { size = 14, color = "icon-weak" }),
			ui.text(env.I18n:T("branches.locals"), { size = 11, weight = "semibold", color = "text-weak" }),
			ui.badge({ text = tostring(#branches.locals) }),
			ui.spacer({ grow = 1 }),
		})
	)

	if localsExpanded then
		for _, lb in branches.locals do
			local moreKey = `branch-local-more:{lb.name}`
			local metaChildren: { UiNode } = {}
			if lb.current then
				table.insert(metaChildren, ui.pill({ text = "HEAD", tone = "accent" }))
			end
			if lb.ahead > 0 then
				table.insert(metaChildren, ui.text(`↑{lb.ahead}`, { size = 11, color = "status-info", mono = true, tabular = true }))
			end
			if lb.behind > 0 then
				table.insert(metaChildren, ui.text(`↓{lb.behind}`, { size = 11, color = "status-warning", mono = true, tabular = true }))
			end
			if lb.gone then
				table.insert(metaChildren, ui.pill({ text = env.I18n:T("branches.gone"), tone = "danger" }))
			end

			table.insert(
				sections,
				ui.frame(BRANCH_ROW, {
					key = `branch-local:{lb.name}`,
					selected = lb.current,
					onPress = view:Handler(function()
						if not lb.current then
							actions.checkout(env, dir, lb.name)
						end
					end),
					onContextMenu = view:Handler(function(ev)
						openLocalBranchMenu(env, dir, repo, lb, { x = ev.x, y = ev.y })
					end),
				}, {
					ui.icon("git-branch", {
						size = 14,
						color = if lb.current then "accent" else "icon-weak",
					}),
					ui.col({ grow = 1, shrink = true, gap = 1 }, {
						ui.text(lb.name, {
							size = 12,
							weight = if lb.current then "semibold" else "regular",
							color = if lb.current then "text-strong" else "text-base",
							truncate = true,
							noWrap = true,
						}),
						if lb.upstream
							then ui.text(lb.upstream, { size = 10, color = "text-weaker", mono = true, truncate = true, noWrap = true })
							else ui.spacer({ h = 0 }),
					}),
					ui.row({ gap = 5, align = "center" }, metaChildren),
					ui.iconButton({
						key = moreKey,
						icon = "more",
						label = lb.name,
						size = "small",
						menuTrigger = true,
						onPress = view:Handler(function()
							openLocalBranchMenu(env, dir, repo, lb, { anchorKey = moreKey })
						end),
					}),
				})
			)
		end
	end

	-- Group remote branches by remote name.
	local byRemote: { [string]: { git.GitRemoteBranch } } = {}
	for _, rName in branches.remoteNames do
		byRemote[rName] = {}
	end
	for _, rb in branches.remotes do
		local bucket = byRemote[rb.remote]
		if bucket == nil then
			bucket = {}
			byRemote[rb.remote] = bucket
		end
		table.insert(bucket, rb)
	end

	for _, rName in branches.remoteNames do
		local list = byRemote[rName] or {}
		local groupKey = `remote:{rName}`
		local expanded = repo.expandedGroups[groupKey] ~= false

		table.insert(
			sections,
			ui.frame(GROUP_HEADER, {
				key = `grp:{groupKey}`,
				onPress = view:Handler(function()
					repo.expandedGroups[groupKey] = not expanded
					state.notify(env)
				end),
			}, {
				ui.icon(if expanded then "chevron-down" else "chevron-right", { size = 14, color = "icon-weak" }),
				ui.icon("folder", { size = 13, color = "icon-weak" }),
				ui.text(rName, { size = 11, weight = "semibold", color = "text-weak" }),
				ui.badge({ text = tostring(#list) }),
				ui.spacer({ grow = 1 }),
				ui.iconButton({
					icon = "fetch",
					label = env.I18n:T("action.fetch"),
					help = `{env.I18n:T("action.fetch")} {rName}`,
					size = "small",
					disabled = repo.busy,
					onPress = view:Handler(function()
						actions.fetch(env, dir, rName)
					end),
				}),
			})
		)

		if expanded then
			for _, rb in list do
				local moreKey = `branch-remote-more:{rb.ref}`
				table.insert(
					sections,
					ui.frame(BRANCH_ROW, {
						key = `branch-remote:{rb.ref}`,
						onPress = view:Handler(function()
							openRemoteBranchMenu(env, dir, repo, rb, { anchorKey = moreKey })
						end),
						onContextMenu = view:Handler(function(ev)
							openRemoteBranchMenu(env, dir, repo, rb, { x = ev.x, y = ev.y })
						end),
					}, {
						ui.icon("git-branch", { size = 14, color = "icon-weaker" }),
						ui.text(rb.name, {
							size = 12,
							color = "text-base",
							truncate = true,
							noWrap = true,
							grow = 1,
							shrink = true,
						}),
						ui.iconButton({
							key = moreKey,
							icon = "more",
							label = rb.ref,
							size = "small",
							menuTrigger = true,
							onPress = view:Handler(function()
								openRemoteBranchMenu(env, dir, repo, rb, { anchorKey = moreKey })
							end),
						}),
					})
				)
			end
		end
	end

	local toolbar = ui.frame(TOOLBAR, {
		ui.button({
			text = env.I18n:T("branches.new"),
			icon = "plus",
			size = "small",
			variant = "neutral",
			disabled = repo.busy,
			onPress = view:Handler(function()
				actions.createBranch(env, dir)
			end),
		}),
		ui.spacer({ grow = 1 }),
		if branches.detached
			then ui.pill({ text = env.I18n:T("branches.detached"), tone = "warning" })
			else ui.spacer({ w = 0 }),
	})

	return ui.col({ grow = 1, w = "full", h = "full", clip = true }, {
		toolbar,
		ui.col({ grow = 1, scrollY = true, pb = 12 }, sections),
	})
end

return viewBranches
