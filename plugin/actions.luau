--!strict
-- Async Git workflows, dialogs, remote selection, and state synchronization.

local git = require("./git")
local graph = require("./graph")
local state = require("./state")

local actions = {}

local PAGE_SIZE = 100

local function showError(env: state.Env, msg: string?)
	env.Toast:Error(env.I18n:T("toast.error"), msg or "Unknown error")
end

local function trim(s: string): string
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function rebuildGraph(env: state.Env, repo: state.RepoState)
	state.releaseSvgs(env, repo)
	repo.layout = graph.layout(repo.commits)
	repo.graphVersion += 1
end

function actions.refresh(env: state.Env, dir: string, keepCount: boolean?)
	local repo = state.getRepo(env, dir)
	repo.refreshSeq += 1
	local seq = repo.refreshSeq
	repo.loading = true
	state.notify(env)

	task.spawn(function()
		local status = git.status(env.Process, dir)
		if repo.refreshSeq ~= seq then
			return
		end
		repo.status = status
		if not status.repo then
			repo.loaded = true
			repo.loading = false
			repo.commits = {}
			repo.hasMore = false
			repo.selectedHash = nil
			repo.shownCommit = nil
			state.closeDiff(repo)
			rebuildGraph(env, repo)
			state.notify(env)
			return
		end

		local branches = git.branches(env.Process, dir)
		if repo.refreshSeq ~= seq then
			return
		end
		repo.branches = branches
		for _, r in branches.remoteNames do
			local key = `remote:{r}`
			if repo.expandedGroups[key] == nil then
				repo.expandedGroups[key] = true
			end
		end

		local scope: state.GraphScope = env.GraphScopeStore:Get()
		local count = if keepCount and #repo.commits > PAGE_SIZE then #repo.commits else PAGE_SIZE
		local commits, hasMore = git.log(env.Process, dir, count, 0, scope == "all", branches.remoteNames)
		if repo.refreshSeq ~= seq then
			return
		end
		repo.commits = commits
		repo.hasMore = hasMore
		rebuildGraph(env, repo)

		-- Validate currently selected commit still exists in log.
		if repo.selectedHash ~= nil then
			local found = false
			for _, c in commits do
				if c.hash == repo.selectedHash then
					found = true
					break
				end
			end
			if not found then
				repo.selectedHash = nil
				repo.shownCommit = nil
			end
		end

		repo.loaded = true
		repo.loading = false
		state.notify(env)

		if repo.selectedHash ~= nil then
			actions.loadCommit(env, dir, repo.selectedHash)
		end
	end)
end

function actions.loadMore(env: state.Env, dir: string)
	local repo = state.getRepo(env, dir)
	if repo.loading or not repo.hasMore then
		return
	end
	local seq = repo.refreshSeq
	local skip = #repo.commits
	repo.loading = true
	state.notify(env)

	task.spawn(function()
		local scope: state.GraphScope = env.GraphScopeStore:Get()
		local more, hasMore = git.log(env.Process, dir, PAGE_SIZE, skip, scope == "all", repo.branches.remoteNames)
		if repo.refreshSeq ~= seq then
			return
		end
		for _, entry in more do
			table.insert(repo.commits, entry)
		end
		repo.hasMore = hasMore
		repo.loading = false
		rebuildGraph(env, repo)
		state.notify(env)
	end)
end

function actions.loadCommit(env: state.Env, dir: string, hash: string)
	local repo = state.getRepo(env, dir)
	repo.selectedHash = hash
	repo.showSeq += 1
	local seq = repo.showSeq
	repo.loadingCommit = true
	state.notify(env)

	task.spawn(function()
		local shown, err = git.show(env.Process, dir, hash)
		if repo.showSeq ~= seq or repo.selectedHash ~= hash then
			return
		end
		repo.loadingCommit = false
		if shown then
			repo.shownCommit = shown
		else
			repo.shownCommit = nil
			if err then
				showError(env, err)
			end
		end
		state.notify(env)
	end)
end

function actions.openCommitFileDiff(env: state.Env, dir: string, commit: git.GitCommitShow, file: git.GitCommitFile)
	local repo = state.getRepo(env, dir)
	repo.diffSeq += 1
	local seq = repo.diffSeq
	repo.selectedFileKey = `commit:{commit.hash}:{file.path}`
	repo.loadingDiff = true
	state.notify(env)

	task.spawn(function()
		local result = git.commitFileDiff(env.Process, dir, commit.hash, file)
		if repo.diffSeq ~= seq then
			return
		end
		if repo.activeDiff and repo.activeDiff.doc then
			repo.activeDiff.doc:Close()
		end
		local doc: DiffDocument? = nil
		if not result.binary then
			doc = env.Diff:FromFiles({
				{
					path = result.path,
					before = result.before,
					after = result.after,
					status = result.status,
				},
			})
		end
		local name = state.splitPath(file.path)
		repo.activeDiff = {
			title = name,
			subtitle = `{commit.short} · {file.path}`,
			path = file.path,
			binary = result.binary,
			error = nil,
			doc = doc,
		}
		repo.loadingDiff = false
		state.notify(env)
	end)
end

function actions.openWorkingFileDiff(env: state.Env, dir: string, change: git.GitChange, staged: boolean)
	local repo = state.getRepo(env, dir)
	repo.diffSeq += 1
	local seq = repo.diffSeq
	repo.selectedFileKey = `work:{if staged then "idx" else "wt"}:{change.path}`
	repo.loadingDiff = true
	state.notify(env)

	task.spawn(function()
		local result = git.workingFileDiff(env.Process, env.Workspace, dir, change, staged)
		if repo.diffSeq ~= seq then
			return
		end
		if repo.activeDiff and repo.activeDiff.doc then
			repo.activeDiff.doc:Close()
		end
		local doc: DiffDocument? = nil
		if not result.binary then
			doc = env.Diff:FromFiles({
				{
					path = result.path,
					before = result.before,
					after = result.after,
					status = result.status,
				},
			})
		end
		local name = state.splitPath(change.path)
		local where = env.I18n:T(if staged then "diff.index" else "diff.worktree")
		repo.activeDiff = {
			title = name,
			subtitle = `{where} · {change.path}`,
			path = change.path,
			binary = result.binary,
			error = nil,
			doc = doc,
		}
		repo.loadingDiff = false
		state.notify(env)
	end)
end

local function withBusy(env: state.Env, dir: string, label: string, fn: (repo: state.RepoState) -> ())
	local repo = state.getRepo(env, dir)
	if repo.busy then
		return
	end
	repo.busy = true
	repo.busyLabel = label
	state.notify(env)

	task.spawn(function()
		local ok, err = pcall(fn, repo)
		repo.busy = false
		repo.busyLabel = nil
		if not ok then
			showError(env, tostring(err))
		end
		state.notify(env)
	end)
end

function actions.fetch(env: state.Env, dir: string, remote: string?)
	withBusy(env, dir, "fetch", function()
		local res = git.fetch(env.Process, dir, remote)
		if not res.ok then
			showError(env, res.error)
			return
		end
		if remote and remote ~= "" then
			env.Toast:Success(env.I18n:T("toast.fetchedRemote", { remote = remote }))
		else
			env.Toast:Success(env.I18n:T("toast.fetched"))
		end
		actions.refresh(env, dir, true)
	end)
end

function actions.pull(env: state.Env, dir: string, ffOnly: boolean?)
	withBusy(env, dir, "pull", function()
		local res = git.pull(env.Process, dir, ffOnly == true)
		if not res.ok then
			showError(env, res.error)
			return
		end
		if res.conflict then
			env.Toast:Show({
				title = env.I18n:T("toast.mergeConflict", { count = #res.conflictPaths }),
				description = table.concat(res.conflictPaths, ", "),
				variant = "error",
			})
			env.TabStore:Set("changes")
		else
			env.Toast:Success(env.I18n:T("toast.pulled"))
		end
		actions.refresh(env, dir, true)
	end)
end

function actions.pullFromRemoteBranch(env: state.Env, dir: string, remoteBranch: git.GitRemoteBranch)
	local repo = state.getRepo(env, dir)
	local target = repo.branches.current or "HEAD"
	task.spawn(function()
		local confirmed = env.Dialog:ConfirmAsync({
			title = env.I18n:T("dialog.merge.title"),
			body = env.I18n:T("dialog.merge.body", { source = remoteBranch.ref, target = target }),
			confirmLabel = env.I18n:T("dialog.merge.confirm"),
		})
		if not confirmed then
			return
		end
		withBusy(env, dir, "pull-remote", function()
			local fRes = git.fetch(env.Process, dir, remoteBranch.remote)
			if not fRes.ok then
				showError(env, fRes.error)
				return
			end
			local mRes = git.merge(env.Process, dir, remoteBranch.ref, false)
			if not mRes.ok then
				showError(env, mRes.error)
				return
			end
			if mRes.conflict then
				env.Toast:Show({
					title = env.I18n:T("toast.mergeConflict", { count = #mRes.conflictPaths }),
					description = table.concat(mRes.conflictPaths, ", "),
					variant = "error",
				})
				env.TabStore:Set("changes")
			elseif mRes.fastForward then
				env.Toast:Success(env.I18n:T("toast.mergedFf"))
			else
				env.Toast:Success(env.I18n:T("toast.merged"))
			end
			actions.refresh(env, dir, true)
		end)
	end)
end

-- Pulls incoming commits into a non-current local branch without checking it out.
-- The branch is fast-forwarded to its upstream; a diverged branch is left untouched.
function actions.updateBranchFromUpstream(env: state.Env, dir: string, branch: string, upstream: string?)
	local repo = state.getRepo(env, dir)
	if branch == repo.branches.current then
		actions.pull(env, dir, true)
		return
	end
	if upstream == nil or upstream == "" then
		showError(env, `Branch '${branch}' has no upstream`)
		return
	end

	withBusy(env, dir, "pull-branch", function()
		local res = git.updateBranchFromUpstream(env.Process, dir, branch, upstream)
		if not res.ok then
			local msg = res.error or ""
			if string.find(msg, "non-fast-forward", 1, true) or string.find(msg, "rejected", 1, true) then
				env.Toast:Show({
					title = env.I18n:T("toast.branchDiverged", { branch = branch, upstream = upstream }),
					variant = "error",
				})
			else
				showError(env, msg)
			end
			return
		end
		if res.updated and res.count > 0 then
			env.Toast:Success(env.I18n:T("toast.branchIncoming", { branch = branch, upstream = upstream, count = res.count }))
		elseif res.updated then
			env.Toast:Success(env.I18n:T("toast.branchUpdated", { branch = branch, upstream = upstream }))
		else
			env.Toast:Info(env.I18n:T("toast.branchUpToDate", { branch = branch, upstream = upstream }))
		end
		actions.refresh(env, dir, true)
	end)
end

local function findLocalBranch(repo: state.RepoState, name: string): git.GitLocalBranch?
	for _, b in repo.branches.locals do
		if b.name == name then
			return b
		end
	end
	return nil
end

function actions.push(env: state.Env, dir: string, branchName: string?)
	local repo = state.getRepo(env, dir)
	local targetBranch = branchName or repo.branches.current
	if not targetBranch or targetBranch == "" then
		showError(env, "Cannot push detached HEAD")
		return
	end

	task.spawn(function()
		local remotes = repo.branches.remoteNames
		if #remotes == 0 then
			remotes = git.remotes(env.Process, dir)
		end
		if #remotes == 0 then
			showError(env, "No Git remotes configured")
			return
		end

		local localInfo = findLocalBranch(repo, targetBranch)
		local upstreamRemote: string? = nil
		if localInfo and localInfo.upstream then
			upstreamRemote = string.match(localInfo.upstream, "^([^/]+)/")
		end

		local chosenRemote: string? = nil
		if #remotes == 1 then
			chosenRemote = remotes[1]
		else
			local options: { DialogSelectOption } = {}
			for _, r in remotes do
				local desc: string? = if r == upstreamRemote then `upstream ({localInfo and localInfo.upstream or ""})` else nil
				table.insert(options, {
					value = r,
					label = r,
					description = desc,
				})
			end
			chosenRemote = env.Dialog:SelectAsync({
				title = env.I18n:T("dialog.pushRemote.title"),
				body = env.I18n:T("dialog.pushRemote.body", { branch = targetBranch }),
				options = options,
				value = upstreamRemote or remotes[1],
				placeholder = env.I18n:T("dialog.pushRemote.placeholder"),
			})
		end

		if chosenRemote == nil then
			return
		end

		local needUpstream = localInfo == nil or localInfo.upstream == nil
		withBusy(env, dir, "push", function()
			local res = git.push(env.Process, dir, targetBranch, chosenRemote :: string, needUpstream)
			if not res.ok then
				showError(env, res.error)
				return
			end
			env.Toast:Success(env.I18n:T("toast.pushed", { target = res.value or `{chosenRemote}/{targetBranch}` }))
			actions.refresh(env, dir, true)
		end)
	end)
end

function actions.checkout(
	env: state.Env,
	dir: string,
	target: string,
	opts: { create: boolean?, startPoint: string?, detach: boolean? }?
)
	withBusy(env, dir, "checkout", function(repo)
		local res = git.checkout(env.Process, dir, target, opts)
		if not res.ok then
			showError(env, res.error)
			return
		end
		state.closeDiff(repo)
		env.Toast:Success(env.I18n:T("toast.checkedOut", { branch = res.value or target }))
		actions.refresh(env, dir, true)
	end)
end

function actions.checkoutPicker(env: state.Env, dir: string)
	local repo = state.getRepo(env, dir)
	task.spawn(function()
		local b = repo.branches
		if not repo.loaded then
			b = git.branches(env.Process, dir)
		end
		local options: { DialogSelectOption } = {}
		local localsGroup = env.I18n:T("branches.locals")
		local remotesGroup = env.I18n:T("branches.remotes")
		for _, lb in b.locals do
			local parts: { string } = {}
			if lb.current then
				table.insert(parts, "HEAD")
			end
			if lb.upstream then
				table.insert(parts, lb.upstream)
			end
			if lb.ahead > 0 then
				table.insert(parts, `↑{lb.ahead}`)
			end
			if lb.behind > 0 then
				table.insert(parts, `↓{lb.behind}`)
			end
			table.insert(options, {
				value = lb.name,
				label = lb.name,
				description = if #parts > 0 then table.concat(parts, " · ") else nil,
				group = localsGroup,
			})
		end
		for _, rb in b.remotes do
			table.insert(options, {
				value = rb.ref,
				label = rb.ref,
				description = rb.remote,
				group = remotesGroup,
			})
		end
		if #options == 0 then
			env.Toast:Info(env.I18n:T("empty.noBranches"))
			return
		end
		local picked = env.Dialog:SelectAsync({
			title = env.I18n:T("dialog.checkout.title"),
			options = options,
			value = b.current,
			placeholder = env.I18n:T("dialog.checkout.placeholder"),
		})
		if picked and picked ~= b.current then
			actions.checkout(env, dir, picked)
		end
	end)
end

function actions.createBranch(env: state.Env, dir: string, startPoint: string?)
	local repo = state.getRepo(env, dir)
	local baseLabel = startPoint or repo.branches.current or "HEAD"
	task.spawn(function()
		local name = env.Dialog:PromptAsync({
			title = env.I18n:T("dialog.newBranch.title"),
			body = env.I18n:T("dialog.newBranch.body", { base = baseLabel }),
			placeholder = env.I18n:T("dialog.newBranch.placeholder"),
			confirmLabel = env.I18n:T("dialog.newBranch.confirm"),
		})
		if name == nil then
			return
		end
		local cleaned = trim(name)
		if cleaned == "" then
			return
		end
		actions.checkout(env, dir, cleaned, { create = true, startPoint = startPoint })
	end)
end

function actions.merge(env: state.Env, dir: string, sourceRef: string, ffOnly: boolean)
	local repo = state.getRepo(env, dir)
	local target = repo.branches.current or "HEAD"
	task.spawn(function()
		local ok = env.Dialog:ConfirmAsync({
			title = env.I18n:T(if ffOnly then "dialog.merge.ffTitle" else "dialog.merge.title"),
			body = env.I18n:T("dialog.merge.body", { source = sourceRef, target = target }),
			confirmLabel = env.I18n:T("dialog.merge.confirm"),
		})
		if not ok then
			return
		end
		withBusy(env, dir, "merge", function(r)
			local res = git.merge(env.Process, dir, sourceRef, ffOnly)
			if not res.ok then
				showError(env, res.error)
				return
			end
			state.closeDiff(r)
			if res.conflict then
				env.Toast:Show({
					title = env.I18n:T("toast.mergeConflict", { count = #res.conflictPaths }),
					description = table.concat(res.conflictPaths, ", "),
					variant = "error",
				})
				env.TabStore:Set("changes")
			elseif res.fastForward then
				env.Toast:Success(env.I18n:T("toast.mergedFf"))
			else
				env.Toast:Success(env.I18n:T("toast.merged"))
			end
			actions.refresh(env, dir, true)
		end)
	end)
end

function actions.abortMerge(env: state.Env, dir: string)
	task.spawn(function()
		local ok = env.Dialog:ConfirmAsync({
			title = env.I18n:T("dialog.abortMerge.title"),
			body = env.I18n:T("dialog.abortMerge.body"),
			confirmLabel = env.I18n:T("dialog.abortMerge.confirm"),
			destructive = true,
		})
		if not ok then
			return
		end
		withBusy(env, dir, "abort-merge", function(repo)
			local res = git.mergeAbort(env.Process, dir)
			if not res.ok then
				showError(env, res.error)
				return
			end
			state.closeDiff(repo)
			env.Toast:Success(env.I18n:T("toast.mergeAborted"))
			actions.refresh(env, dir, true)
		end)
	end)
end

function actions.cherryPick(env: state.Env, dir: string, commit: git.GitLogEntry)
	local repo = state.getRepo(env, dir)
	local current = repo.branches.current or "HEAD"
	task.spawn(function()
		local ok = env.Dialog:ConfirmAsync({
			title = env.I18n:T("menu.cherryPick", { current = current }),
			body = `{commit.short} — {commit.subject}`,
			confirmLabel = "Cherry-pick",
		})
		if not ok then
			return
		end
		withBusy(env, dir, "cherry-pick", function()
			local res = git.cherryPick(env.Process, dir, commit.hash)
			if not res.ok then
				showError(env, res.error)
				return
			end
			env.Toast:Success(env.I18n:T("toast.cherryPicked"))
			actions.refresh(env, dir, true)
		end)
	end)
end

function actions.renameBranch(env: state.Env, dir: string, from: string)
	task.spawn(function()
		local nextName = env.Dialog:PromptAsync({
			title = env.I18n:T("dialog.renameBranch.title"),
			body = env.I18n:T("dialog.renameBranch.body", { name = from }),
			initial = from,
			confirmLabel = env.I18n:T("dialog.renameBranch.confirm"),
		})
		if nextName == nil then
			return
		end
		local cleaned = trim(nextName)
		if cleaned == "" or cleaned == from then
			return
		end
		withBusy(env, dir, "rename", function()
			local res = git.renameBranch(env.Process, dir, from, cleaned)
			if not res.ok then
				showError(env, res.error)
				return
			end
			env.Toast:Success(env.I18n:T("toast.renamed", { from = from, to = cleaned }))
			actions.refresh(env, dir, true)
		end)
	end)
end

function actions.deleteBranch(env: state.Env, dir: string, name: string, force: boolean)
	task.spawn(function()
		local ok = env.Dialog:ConfirmAsync({
			title = env.I18n:T("dialog.deleteBranch.title"),
			body = env.I18n:T(if force then "dialog.deleteBranch.forceBody" else "dialog.deleteBranch.body", { name = name }),
			confirmLabel = env.I18n:T("dialog.deleteBranch.confirm"),
			destructive = true,
		})
		if not ok then
			return
		end
		withBusy(env, dir, "delete-branch", function()
			local res = git.deleteBranch(env.Process, dir, name, force)
			if not res.ok then
				local err = res.error or ""
				if not force and string.find(err, "not fully merged", 1, true) then
					local forceOk = env.Dialog:ConfirmAsync({
						title = env.I18n:T("dialog.deleteBranch.title"),
						body = env.I18n:T("dialog.deleteBranch.forceBody", { name = name }),
						confirmLabel = env.I18n:T("menu.deleteForce"),
						destructive = true,
					})
					if forceOk then
						local forceRes = git.deleteBranch(env.Process, dir, name, true)
						if not forceRes.ok then
							showError(env, forceRes.error)
							return
						end
					else
						return
					end
				else
					showError(env, res.error)
					return
				end
			end
			env.Toast:Success(env.I18n:T("toast.deleted", { name = name }))
			actions.refresh(env, dir, true)
		end)
	end)
end

function actions.stage(env: state.Env, dir: string, paths: { string }?)
	withBusy(env, dir, "stage", function()
		local res = git.stage(env.Process, dir, paths)
		if not res.ok then
			showError(env, res.error)
			return
		end
		actions.refresh(env, dir, true)
	end)
end

function actions.unstage(env: state.Env, dir: string, paths: { string }?)
	withBusy(env, dir, "unstage", function()
		local res = git.unstage(env.Process, dir, paths)
		if not res.ok then
			showError(env, res.error)
			return
		end
		actions.refresh(env, dir, true)
	end)
end

function actions.discard(env: state.Env, dir: string, change: git.GitChange)
	task.spawn(function()
		local ok = env.Dialog:ConfirmAsync({
			title = env.I18n:T("dialog.discard.title"),
			body = env.I18n:T("dialog.discard.body", { path = change.path }),
			confirmLabel = env.I18n:T("dialog.discard.confirm"),
			destructive = true,
		})
		if not ok then
			return
		end
		withBusy(env, dir, "discard", function(repo)
			local res = git.discard(env.Process, env.Workspace, dir, change)
			if not res.ok then
				showError(env, res.error)
				return
			end
			state.closeDiff(repo)
			actions.refresh(env, dir, true)
		end)
	end)
end

function actions.commit(env: state.Env, dir: string)
	local repo = state.getRepo(env, dir)
	local msg = trim(env.CommitEditor:Text())
	if msg == "" then
		return
	end
	withBusy(env, dir, "commit", function(r)
		local res = git.commit(env.Process, dir, msg, r.amend)
		if not res.ok then
			showError(env, res.error)
			return
		end
		env.CommitEditor:SetText("")
		r.amend = false
		state.closeDiff(r)
		env.Toast:Success(env.I18n:T("toast.committed", { hash = res.value or "" }))
		actions.refresh(env, dir, true)
	end)
end

function actions.copyText(env: state.Env, value: string)
	env.System:CopyText(value)
	env.Toast:Info(env.I18n:T("toast.copied", { value = value }))
end

return actions
