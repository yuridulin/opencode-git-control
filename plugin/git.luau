--!strict
-- System `git` CLI runner and parsers (porcelain v2, for-each-ref, log, diff-tree, mutations).

local git = {}

export type GitChangeKind = "modified" | "added" | "deleted" | "renamed" | "copied" | "untracked" | "unmerged"

export type GitChange = {
	path: string,
	origPath: string?,
	index: string,
	worktree: string,
	kind: GitChangeKind,
}

export type GitStatus = {
	repo: boolean,
	branch: string?,
	detached: boolean,
	upstream: string?,
	ahead: number,
	behind: number,
	merging: boolean,
	changes: { GitChange },
}

export type GitHead = {
	hash: string,
	short: string,
}

export type GitLocalBranch = {
	name: string,
	current: boolean,
	upstream: string?,
	ahead: number,
	behind: number,
	gone: boolean,
}

export type GitRemoteBranch = {
	remote: string,
	name: string,
	ref: string,
}

export type GitBranches = {
	current: string?,
	detached: boolean,
	head: GitHead?,
	locals: { GitLocalBranch },
	remotes: { GitRemoteBranch },
	remoteNames: { string },
}

export type RefBadgeKind = "head" | "local" | "remote" | "tag"

export type RefBadge = {
	label: string,
	kind: RefBadgeKind,
}

export type GitLogEntry = {
	hash: string,
	short: string,
	parents: { string },
	refs: { RefBadge },
	isHead: boolean,
	author: string,
	timestampMs: number,
	subject: string,
}

export type GitCommitFile = {
	path: string,
	origPath: string?,
	kind: GitChangeKind,
	additions: number?,
	deletions: number?,
}

export type GitCommitShow = {
	hash: string,
	short: string,
	parents: { string },
	author: string,
	authorMs: number,
	committer: string,
	committerMs: number,
	subject: string,
	body: string,
	files: { GitCommitFile },
}

export type GitFileDiff = {
	path: string,
	before: string?,
	after: string?,
	binary: boolean,
	status: CustomDiffFileStatus,
}

export type GitMergeResult = {
	ok: boolean,
	fastForward: boolean,
	conflict: boolean,
	conflictPaths: { string },
	hash: string?,
	error: string?,
}

export type GitActionResult = {
	ok: boolean,
	value: string?,
	error: string?,
}

export type GitUpdateBranchResult = {
	ok: boolean,
	updated: boolean,
	count: number,
	error: string?,
}

local TIMEOUT_LOCAL = 30
local TIMEOUT_NETWORK = 120
local GIT_ENV: { [string]: string } = {
	LC_ALL = "C",
	GIT_TERMINAL_PROMPT = "0",
}

local function trim(s: string): string
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function trimTrailingNewlines(s: string): string
	return (string.gsub(s, "[\r\n]+$", ""))
end

local function run(proc: ProcessService, dir: string, args: { string }, timeout: number?): ProcessOutput
	local fullArgs: { string } = { "--no-pager" }
	for _, a in args do
		table.insert(fullArgs, a)
	end
	return proc:RunAsync({
		program = "git",
		args = fullArgs,
		cwd = dir,
		env = GIT_ENV,
		timeout = timeout or TIMEOUT_LOCAL,
	})
end

local function errMessage(out: ProcessOutput): string
	if out.timedOut then
		return "git timed out"
	end
	if out.error and out.error ~= "" then
		return out.error
	end
	local msg = trim(out.stderr)
	if msg ~= "" then
		return msg
	end
	local stdoutMsg = trim(out.stdout)
	if stdoutMsg ~= "" then
		return stdoutMsg
	end
	return `git exited with code {out.code or -1}`
end

local function isBinaryText(text: string?): boolean
	if text == nil then
		return false
	end
	return string.find(text, "\0", 1, true) ~= nil
end

local function splitParents(raw: string): { string }
	local out: { string } = {}
	for token in string.gmatch(raw, "%S+") do
		table.insert(out, token)
	end
	return out
end

local function parseAheadBehind(track: string): (number, number, boolean)
	local ahead = 0
	local behind = 0
	local gone = string.find(track, "gone", 1, true) ~= nil
	local a = string.match(track, "ahead (%d+)")
	if a then
		ahead = tonumber(a) or 0
	end
	local b = string.match(track, "behind (%d+)")
	if b then
		behind = tonumber(b) or 0
	end
	return ahead, behind, gone
end

local function kindFromStatusCode(code: string): GitChangeKind
	local c = string.sub(code, 1, 1)
	if c == "A" then
		return "added"
	elseif c == "D" then
		return "deleted"
	elseif c == "R" then
		return "renamed"
	elseif c == "C" then
		return "copied"
	elseif c == "U" then
		return "unmerged"
	elseif c == "?" then
		return "untracked"
	end
	return "modified"
end

local function diffStatusFromKind(kind: GitChangeKind): CustomDiffFileStatus
	if kind == "added" or kind == "untracked" then
		return "added"
	elseif kind == "deleted" then
		return "deleted"
	elseif kind == "renamed" or kind == "copied" then
		return "renamed"
	end
	return "modified"
end

local function refExists(proc: ProcessService, dir: string, fullRef: string): boolean
	local out = run(proc, dir, { "show-ref", "--verify", "--quiet", fullRef })
	return out.ok
end

local function mergeInProgress(proc: ProcessService, dir: string): boolean
	local out = run(proc, dir, { "rev-parse", "--verify", "-q", "MERGE_HEAD" })
	return out.ok
end

local function unmergedPaths(proc: ProcessService, dir: string): { string }
	local out = run(proc, dir, { "diff", "--name-only", "--diff-filter=U", "-z" })
	local paths: { string } = {}
	if not out.ok then
		return paths
	end
	for _, entry in string.split(out.stdout, "\0") do
		if entry ~= "" then
			table.insert(paths, (string.gsub(entry, "\\", "/")))
		end
	end
	return paths
end

local function parseRefs(decorations: string, remoteSet: { [string]: boolean }): ({ RefBadge }, boolean)
	local badges: { RefBadge } = {}
	local isHead = false
	if decorations == "" then
		return badges, false
	end
	for _, rawPart in string.split(decorations, ",") do
		local item = trim(rawPart)
		if item ~= "" then
			local headTarget = string.match(item, "^HEAD %-> (.+)$")
			if headTarget then
				isHead = true
				table.insert(badges, { label = headTarget, kind = "head" })
			elseif item == "HEAD" then
				isHead = true
				table.insert(badges, { label = "HEAD", kind = "head" })
			else
				local tagName = string.match(item, "^tag: (.+)$")
				if tagName then
					table.insert(badges, { label = tagName, kind = "tag" })
				elseif not string.match(item, "/HEAD$") then
					local prefix = string.match(item, "^([^/]+)/")
					if prefix and remoteSet[prefix] then
						table.insert(badges, { label = item, kind = "remote" })
					else
						table.insert(badges, { label = item, kind = "local" })
					end
				end
			end
		end
	end
	return badges, isHead
end

function git.status(proc: ProcessService, dir: string): GitStatus
	local out = run(proc, dir, { "status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all" })
	if not out.ok then
		return {
			repo = false,
			branch = nil,
			detached = false,
			upstream = nil,
			ahead = 0,
			behind = 0,
			merging = false,
			changes = {},
		}
	end

	local branch: string? = nil
	local detached = false
	local upstream: string? = nil
	local ahead = 0
	local behind = 0
	local changes: { GitChange } = {}

	local tokens = string.split(out.stdout, "\0")
	local i = 1
	while i <= #tokens do
		local entry = tokens[i]
		i += 1
		if entry ~= "" then
			local prefix = string.sub(entry, 1, 2)
			if prefix == "# " then
				local headVal = string.match(entry, "^# branch%.head (.+)$")
				if headVal then
					if headVal == "(detached)" then
						detached = true
						branch = nil
					elseif headVal ~= "(initial)" then
						branch = headVal
					end
				else
					local upVal = string.match(entry, "^# branch%.upstream (.+)$")
					if upVal then
						upstream = upVal
					else
						local abA, abB = string.match(entry, "^# branch%.ab %+(%d+) %-(%d+)$")
						if abA and abB then
							ahead = tonumber(abA) or 0
							behind = tonumber(abB) or 0
						end
					end
				end
			elseif prefix == "1 " then
				-- 1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
				local xy = string.sub(entry, 3, 4)
				local idx = string.sub(xy, 1, 1)
				local wt = string.sub(xy, 2, 2)
				local pos: number? = 1
				for _ = 1, 8 do
					local found = string.find(entry, " ", pos :: number, true)
					if not found then
						pos = nil
						break
					end
					pos = found + 1
				end
				if pos then
					local path = string.gsub(string.sub(entry, pos), "\\", "/")
					local primary = if idx ~= "." then idx else wt
					table.insert(changes, {
						path = path,
						origPath = nil,
						index = idx,
						worktree = wt,
						kind = kindFromStatusCode(primary),
					})
				end
			elseif prefix == "2 " then
				-- 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X><score> <path>\0<origPath>
				local xy = string.sub(entry, 3, 4)
				local idx = string.sub(xy, 1, 1)
				local wt = string.sub(xy, 2, 2)
				local pos: number? = 1
				for _ = 1, 9 do
					local found = string.find(entry, " ", pos :: number, true)
					if not found then
						pos = nil
						break
					end
					pos = found + 1
				end
				local origPath: string? = nil
				if i <= #tokens then
					origPath = string.gsub(tokens[i], "\\", "/")
					i += 1
				end
				if pos then
					local path = string.gsub(string.sub(entry, pos), "\\", "/")
					table.insert(changes, {
						path = path,
						origPath = origPath,
						index = idx,
						worktree = wt,
						kind = if idx == "C" then "copied" else "renamed",
					})
				end
			elseif prefix == "u " then
				-- u <XY> <sub> <m1> <m2> <m3> <mW> <h1> <h2> <h3> <path>
				local xy = string.sub(entry, 3, 4)
				local pos: number? = 1
				for _ = 1, 10 do
					local found = string.find(entry, " ", pos :: number, true)
					if not found then
						pos = nil
						break
					end
					pos = found + 1
				end
				if pos then
					local path = string.gsub(string.sub(entry, pos), "\\", "/")
					table.insert(changes, {
						path = path,
						origPath = nil,
						index = string.sub(xy, 1, 1),
						worktree = string.sub(xy, 2, 2),
						kind = "unmerged",
					})
				end
			elseif prefix == "? " then
				local path = string.gsub(string.sub(entry, 3), "\\", "/")
				table.insert(changes, {
					path = path,
					origPath = nil,
					index = "?",
					worktree = "?",
					kind = "untracked",
				})
			end
		end
	end

	return {
		repo = true,
		branch = branch,
		detached = detached,
		upstream = upstream,
		ahead = ahead,
		behind = behind,
		merging = mergeInProgress(proc, dir),
		changes = changes,
	}
end

function git.remotes(proc: ProcessService, dir: string): { string }
	local out = run(proc, dir, { "remote" })
	local list: { string } = {}
	if not out.ok then
		return list
	end
	for _, line in string.split(out.stdout, "\n") do
		local name = trim(line)
		if name ~= "" then
			table.insert(list, name)
		end
	end
	table.sort(list)
	return list
end

function git.branches(proc: ProcessService, dir: string): GitBranches
	local sym = run(proc, dir, { "symbolic-ref", "--short", "-q", "HEAD" })
	local current: string? = if sym.ok and trim(sym.stdout) ~= "" then trim(sym.stdout) else nil

	local head: GitHead? = nil
	local revHead = run(proc, dir, { "rev-parse", "HEAD" })
	if revHead.ok then
		local h = trim(revHead.stdout)
		if h ~= "" then
			local revShort = run(proc, dir, { "rev-parse", "--short", "HEAD" })
			local short = if revShort.ok and trim(revShort.stdout) ~= "" then trim(revShort.stdout) else string.sub(h, 1, 7)
			head = { hash = h, short = short }
		end
	end
	local detached = current == nil and head ~= nil

	local remoteNames = git.remotes(proc, dir)
	local locals: { GitLocalBranch } = {}
	local remotes: { GitRemoteBranch } = {}

	local refsOut = run(proc, dir, {
		"for-each-ref",
		"--format=%(refname)%09%(refname:short)%09%(HEAD)%09%(upstream:short)%09%(upstream:track,nobracket)",
		"refs/heads",
		"refs/remotes",
	})
	if refsOut.ok then
		for _, rawLine in string.split(refsOut.stdout, "\n") do
			local line = string.gsub(rawLine, "\r$", "")
			if line ~= "" then
				local parts = string.split(line, "\t")
				local refname = parts[1] or ""
				local short = parts[2] or ""
				local isHead = (parts[3] or "") == "*"
				local upRaw = trim(parts[4] or "")
				local upstream: string? = if upRaw ~= "" then upRaw else nil
				local track = parts[5] or ""

				local localName = string.match(refname, "^refs/heads/(.+)$")
				if localName then
					local ahead, behind, gone = parseAheadBehind(track)
					table.insert(locals, {
						name = localName,
						current = isHead,
						upstream = upstream,
						ahead = ahead,
						behind = behind,
						gone = gone,
					})
				else
					local rest = string.match(refname, "^refs/remotes/(.+)$")
					if rest and not string.match(rest, "/HEAD$") and not string.match(short, "/HEAD$") then
						local remote, bName = string.match(rest, "^([^/]+)/(.+)$")
						if remote and bName then
							table.insert(remotes, {
								remote = remote,
								name = bName,
								ref = short,
							})
						end
					end
				end
			end
		end
	end

	table.sort(locals, function(a, b)
		if a.current ~= b.current then
			return a.current
		end
		return a.name < b.name
	end)
	table.sort(remotes, function(a, b)
		if a.remote ~= b.remote then
			return a.remote < b.remote
		end
		return a.name < b.name
	end)

	return {
		current = current,
		detached = detached,
		head = head,
		locals = locals,
		remotes = remotes,
		remoteNames = remoteNames,
	}
end

function git.log(
	proc: ProcessService,
	dir: string,
	limit: number,
	skip: number,
	allBranches: boolean,
	remoteNames: { string }
): ({ GitLogEntry }, boolean)
	local args: { string } = {
		"log",
		"-n",
		tostring(limit + 1),
		`--skip={skip}`,
		"--decorate=short",
		"--pretty=format:%H%x1f%h%x1f%P%x1f%D%x1f%an%x1f%at%x1f%s%x1e",
	}
	if allBranches then
		table.insert(args, "--all")
	end

	local out = run(proc, dir, args)
	if not out.ok then
		return {}, false
	end

	local remoteSet: { [string]: boolean } = {}
	for _, r in remoteNames do
		remoteSet[r] = true
	end

	local entries: { GitLogEntry } = {}
	for _, rawRec in string.split(out.stdout, "\x1e") do
		local rec = string.gsub(rawRec, "^[\r\n]+", "")
		if rec ~= "" then
			local fields = string.split(rec, "\x1f")
			if #fields >= 7 then
				local badges, isHead = parseRefs(fields[4], remoteSet)
				local tsSec = tonumber(fields[6]) or 0
				table.insert(entries, {
					hash = fields[1],
					short = fields[2],
					parents = splitParents(fields[3]),
					refs = badges,
					isHead = isHead,
					author = fields[5],
					timestampMs = tsSec * 1000,
					subject = fields[7],
				})
			end
		end
	end

	local hasMore = false
	if #entries > limit then
		hasMore = true
		table.remove(entries)
	end
	return entries, hasMore
end

local function commitFiles(proc: ProcessService, dir: string, hash: string): { GitCommitFile }
	local statusOut = run(proc, dir, {
		"diff-tree",
		"--no-commit-id",
		"--name-status",
		"-r",
		"-M",
		"-C",
		"--root",
		"-m",
		"--first-parent",
		"-z",
		hash,
	})
	if not statusOut.ok then
		return {}
	end

	local statsMap: { [string]: { add: number?, del: number? } } = {}
	local numOut = run(proc, dir, {
		"diff-tree",
		"--no-commit-id",
		"--numstat",
		"-r",
		"-M",
		"-C",
		"--root",
		"-m",
		"--first-parent",
		"-z",
		hash,
	})
	if numOut.ok then
		local nTokens = string.split(numOut.stdout, "\0")
		local ni = 1
		while ni <= #nTokens do
			local tok = nTokens[ni]
			ni += 1
			if tok ~= "" then
				local addS, delS, pathPart = string.match(tok, "^([^\t]+)\t([^\t]+)\t(.*)$")
				if addS and delS then
					local targetPath = pathPart or ""
					if targetPath == "" then
						-- Rename/copy in numstat -z: next two tokens are origPath and newPath.
						local _orig = nTokens[ni]
						local newP = nTokens[ni + 1]
						ni += 2
						targetPath = newP or ""
					end
					if targetPath ~= "" then
						local norm = string.gsub(targetPath, "\\", "/")
						statsMap[norm] = {
							add = if addS == "-" then nil else tonumber(addS),
							del = if delS == "-" then nil else tonumber(delS),
						}
					end
				end
			end
		end
	end

	local files: { GitCommitFile } = {}
	local sTokens = string.split(statusOut.stdout, "\0")
	local si = 1
	while si <= #sTokens do
		local code = sTokens[si]
		si += 1
		if code ~= "" then
			local first = string.sub(code, 1, 1)
			if first == "R" or first == "C" then
				local origP = sTokens[si]
				local newP = sTokens[si + 1]
				si += 2
				if newP and newP ~= "" then
					local normNew = string.gsub(newP, "\\", "/")
					local normOrig = if origP then string.gsub(origP, "\\", "/") else nil
					local st = statsMap[normNew]
					table.insert(files, {
						path = normNew,
						origPath = normOrig,
						kind = kindFromStatusCode(first),
						additions = if st then st.add else nil,
						deletions = if st then st.del else nil,
					})
				end
			else
				local p = sTokens[si]
				si += 1
				if p and p ~= "" then
					local norm = string.gsub(p, "\\", "/")
					local st = statsMap[norm]
					table.insert(files, {
						path = norm,
						origPath = nil,
						kind = kindFromStatusCode(first),
						additions = if st then st.add else nil,
						deletions = if st then st.del else nil,
					})
				end
			end
		end
	end
	return files
end

function git.show(proc: ProcessService, dir: string, hash: string): (GitCommitShow?, string?)
	local out = run(proc, dir, {
		"log",
		"-1",
		"--pretty=format:%H%x1f%h%x1f%P%x1f%an%x1f%at%x1f%cn%x1f%ct%x1f%s%x1e%b",
		hash,
	})
	if not out.ok then
		return nil, errMessage(out)
	end
	local sep = string.find(out.stdout, "\x1e", 1, true)
	local meta = if sep then string.sub(out.stdout, 1, sep - 1) else out.stdout
	local body = if sep then trimTrailingNewlines(string.sub(out.stdout, sep + 1)) else ""
	local fields = string.split(meta, "\x1f")
	if #fields < 8 then
		return nil, "unexpected git show output"
	end
	local files = commitFiles(proc, dir, fields[1])
	return {
		hash = fields[1],
		short = fields[2],
		parents = splitParents(fields[3]),
		author = fields[4],
		authorMs = (tonumber(fields[5]) or 0) * 1000,
		committer = fields[6],
		committerMs = (tonumber(fields[7]) or 0) * 1000,
		subject = fields[8],
		body = body,
		files = files,
	}, nil
end

local function showBlob(proc: ProcessService, dir: string, spec: string): string?
	local out = run(proc, dir, { "show", spec })
	if not out.ok then
		return nil
	end
	return out.stdout
end

function git.commitFileDiff(
	proc: ProcessService,
	dir: string,
	hash: string,
	file: GitCommitFile
): GitFileDiff
	local beforeText: string? = nil
	if file.kind ~= "added" then
		local parentOut = run(proc, dir, { "rev-parse", "--verify", "-q", `{hash}^1` })
		if parentOut.ok then
			local parentHash = trim(parentOut.stdout)
			if parentHash ~= "" then
				beforeText = showBlob(proc, dir, `{parentHash}:{file.origPath or file.path}`)
			end
		end
	end

	local afterText: string? = nil
	if file.kind ~= "deleted" then
		afterText = showBlob(proc, dir, `{hash}:{file.path}`)
	end

	local binary = isBinaryText(beforeText) or isBinaryText(afterText)
	return {
		path = file.path,
		before = if binary then nil else beforeText,
		after = if binary then nil else afterText,
		binary = binary,
		status = diffStatusFromKind(file.kind),
	}
end

function git.workingFileDiff(
	proc: ProcessService,
	workspace: WorkspaceService,
	dir: string,
	change: GitChange,
	staged: boolean
): GitFileDiff
	local beforeText: string? = nil
	local afterText: string? = nil

	if staged then
		if change.index ~= "A" then
			beforeText = showBlob(proc, dir, `HEAD:{change.origPath or change.path}`)
		end
		if change.index ~= "D" then
			afterText = showBlob(proc, dir, `:{change.path}`)
		end
	else
		if change.kind ~= "untracked" then
			beforeText = showBlob(proc, dir, `:{change.origPath or change.path}`)
			if beforeText == nil then
				beforeText = showBlob(proc, dir, `HEAD:{change.origPath or change.path}`)
			end
		end
		if change.worktree ~= "D" and change.kind ~= "deleted" then
			local readRes = workspace:ReadFileAsync(change.path)
			if readRes.ok and readRes.content ~= nil then
				afterText = readRes.content
			else
				-- Fallback if workspace is not local or binary
				local raw = workspace:ReadBytesAsync(change.path)
				if raw ~= nil then
					local str = buffer.tostring(raw)
					afterText = str
				end
			end
		end
	end

	local binary = isBinaryText(beforeText) or isBinaryText(afterText)
	local status: CustomDiffFileStatus
	if staged then
		status = diffStatusFromKind(kindFromStatusCode(change.index))
	elseif change.kind == "untracked" then
		status = "added"
	else
		status = diffStatusFromKind(kindFromStatusCode(change.worktree))
	end

	return {
		path = change.path,
		before = if binary then nil else beforeText,
		after = if binary then nil else afterText,
		binary = binary,
		status = status,
	}
end

function git.stage(proc: ProcessService, dir: string, paths: { string }?): GitActionResult
	local args: { string }
	if paths and #paths > 0 then
		args = { "add", "--" }
		for _, p in paths do
			table.insert(args, p)
		end
	else
		args = { "add", "-A" }
	end
	local out = run(proc, dir, args)
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true }
end

function git.unstage(proc: ProcessService, dir: string, paths: { string }?): GitActionResult
	local hasHead = run(proc, dir, { "rev-parse", "--verify", "-q", "HEAD" }).ok
	local args: { string }
	if hasHead then
		args = { "reset", "-q", "HEAD" }
		if paths and #paths > 0 then
			table.insert(args, "--")
			for _, p in paths do
				table.insert(args, p)
			end
		end
	else
		args = { "rm", "--cached", "-q", "-r" }
		if paths and #paths > 0 then
			table.insert(args, "--")
			for _, p in paths do
				table.insert(args, p)
			end
		else
			table.insert(args, "--")
			table.insert(args, ".")
		end
	end
	local out = run(proc, dir, args)
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true }
end

function git.discard(
	proc: ProcessService,
	workspace: WorkspaceService,
	dir: string,
	change: GitChange
): GitActionResult
	if change.kind == "untracked" then
		local res = workspace:DeleteFileAsync(change.path)
		if not res.ok then
			return { ok = false, error = res.error or "failed to delete file" }
		end
		return { ok = true }
	end
	local out = run(proc, dir, { "checkout", "--", change.path })
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true }
end

function git.commit(proc: ProcessService, dir: string, message: string, amend: boolean): GitActionResult
	local args: { string } = { "commit" }
	if amend then
		table.insert(args, "--amend")
	end
	table.insert(args, "-m")
	table.insert(args, message)
	local out = run(proc, dir, args)
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	local headOut = run(proc, dir, { "rev-parse", "--short", "HEAD" })
	local short = if headOut.ok then trim(headOut.stdout) else ""
	return { ok = true, value = short }
end

function git.checkout(
	proc: ProcessService,
	dir: string,
	target: string,
	opts: { create: boolean?, startPoint: string?, detach: boolean? }?
): GitActionResult
	if opts and opts.create then
		local chk = run(proc, dir, { "check-ref-format", "--branch", target })
		if not chk.ok then
			return { ok = false, error = errMessage(chk) }
		end
		local args: { string } = { "checkout", "-b", target }
		if opts.startPoint and opts.startPoint ~= "" then
			table.insert(args, opts.startPoint)
		end
		local out = run(proc, dir, args)
		if not out.ok then
			return { ok = false, error = errMessage(out) }
		end
		return { ok = true, value = target }
	end

	if opts and opts.detach then
		local out = run(proc, dir, { "checkout", "--detach", target })
		if not out.ok then
			return { ok = false, error = errMessage(out) }
		end
		return { ok = true, value = target }
	end

	if refExists(proc, dir, `refs/heads/{target}`) then
		local out = run(proc, dir, { "checkout", target })
		if not out.ok then
			return { ok = false, error = errMessage(out) }
		end
		return { ok = true, value = target }
	end

	if refExists(proc, dir, `refs/remotes/{target}`) then
		local localName = string.match(target, "^[^/]+/(.+)$") or target
		if refExists(proc, dir, `refs/heads/{localName}`) then
			local out = run(proc, dir, { "checkout", localName })
			if not out.ok then
				return { ok = false, error = errMessage(out) }
			end
			return { ok = true, value = localName }
		else
			local out = run(proc, dir, { "checkout", "--track", `refs/remotes/{target}` })
			if not out.ok then
				return { ok = false, error = errMessage(out) }
			end
			return { ok = true, value = localName }
		end
	end

	local out = run(proc, dir, { "checkout", target })
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true, value = target }
end

function git.fetch(proc: ProcessService, dir: string, remote: string?): GitActionResult
	local args: { string }
	if remote and remote ~= "" then
		args = { "fetch", "--prune", "--", remote }
	else
		args = { "fetch", "--all", "--prune" }
	end
	local out = run(proc, dir, args, TIMEOUT_NETWORK)
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true }
end

-- Fast-forwards a non-current local branch to its upstream without checking it out.
-- Uses a fetch refspec, so git itself refuses the update when the branch has diverged.
function git.updateBranchFromUpstream(
	proc: ProcessService,
	dir: string,
	branch: string,
	upstream: string
): GitUpdateBranchResult
	-- Upstream is "remote/branch", but a remote name may itself contain slashes.
	local remote: string? = nil
	for _, name in git.remotes(proc, dir) do
		if string.sub(upstream, 1, #name + 1) == name .. "/" and (remote == nil or #name > #remote) then
			remote = name
		end
	end
	local resolvedRemote: string
	local upstreamBranch: string
	if remote then
		resolvedRemote = remote
		upstreamBranch = string.sub(upstream, #remote + 2)
	else
		-- A local upstream ("main" tracking another local branch): fetch from this repository.
		resolvedRemote = "."
		upstreamBranch = upstream
	end
	if upstreamBranch == "" then
		return { ok = false, updated = false, count = 0, error = `Cannot parse upstream '${upstream}'` }
	end

	local beforeOut = run(proc, dir, { "rev-parse", "--verify", "-q", `refs/heads/${branch}` })
	local before = if beforeOut.ok then trim(beforeOut.stdout) else ""

	local out = run(proc, dir, { "fetch", resolvedRemote, `${upstreamBranch}:refs/heads/${branch}` }, TIMEOUT_NETWORK)
	if not out.ok then
		return { ok = false, updated = false, count = 0, error = errMessage(out) }
	end

	local afterOut = run(proc, dir, { "rev-parse", "--verify", "-q", `refs/heads/${branch}` })
	local after = if afterOut.ok then trim(afterOut.stdout) else ""
	if before == "" or after == "" or before == after then
		return { ok = true, updated = false, count = 0 }
	end

	local countOut = run(proc, dir, { "rev-list", "--count", `${before}..${after}` })
	local count = if countOut.ok then tonumber(trim(countOut.stdout)) or 0 else 0
	return { ok = true, updated = true, count = count }
end

function git.merge(proc: ProcessService, dir: string, branch: string, ffOnly: boolean): GitMergeResult
	local args: { string } = { "merge", "--no-edit" }
	if ffOnly then
		table.insert(args, "--ff-only")
	end
	table.insert(args, "--")
	table.insert(args, branch)

	local out = run(proc, dir, args)
	if out.ok then
		local headOut = run(proc, dir, { "rev-parse", "--short", "HEAD" })
		local hash = if headOut.ok then trim(headOut.stdout) else nil
		local isMergeCommit = run(proc, dir, { "rev-parse", "--verify", "-q", "HEAD^2" }).ok
		return {
			ok = true,
			fastForward = not isMergeCommit,
			conflict = false,
			conflictPaths = {},
			hash = hash,
		}
	end

	if mergeInProgress(proc, dir) then
		return {
			ok = true,
			fastForward = false,
			conflict = true,
			conflictPaths = unmergedPaths(proc, dir),
		}
	end

	return {
		ok = false,
		fastForward = false,
		conflict = false,
		conflictPaths = {},
		error = errMessage(out),
	}
end

function git.pull(proc: ProcessService, dir: string, ffOnly: boolean): GitMergeResult
	local args: { string } = { "pull", "--no-edit" }
	if ffOnly then
		table.insert(args, "--ff-only")
	end
	local out = run(proc, dir, args, TIMEOUT_NETWORK)
	if out.ok then
		local headOut = run(proc, dir, { "rev-parse", "--short", "HEAD" })
		local hash = if headOut.ok then trim(headOut.stdout) else nil
		local isMergeCommit = run(proc, dir, { "rev-parse", "--verify", "-q", "HEAD^2" }).ok
		return {
			ok = true,
			fastForward = not isMergeCommit,
			conflict = false,
			conflictPaths = {},
			hash = hash,
		}
	end
	if mergeInProgress(proc, dir) then
		return {
			ok = true,
			fastForward = false,
			conflict = true,
			conflictPaths = unmergedPaths(proc, dir),
		}
	end
	return {
		ok = false,
		fastForward = false,
		conflict = false,
		conflictPaths = {},
		error = errMessage(out),
	}
end

function git.mergeAbort(proc: ProcessService, dir: string): GitActionResult
	local out = run(proc, dir, { "merge", "--abort" })
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true }
end

function git.cherryPick(proc: ProcessService, dir: string, hash: string): GitActionResult
	local out = run(proc, dir, { "cherry-pick", hash })
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true }
end

function git.push(
	proc: ProcessService,
	dir: string,
	branch: string,
	remote: string,
	setUpstream: boolean
): GitActionResult
	local args: { string } = { "push" }
	if setUpstream then
		table.insert(args, "-u")
	end
	table.insert(args, "--")
	table.insert(args, remote)
	table.insert(args, branch)
	local out = run(proc, dir, args, TIMEOUT_NETWORK)
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true, value = `{remote}/{branch}` }
end

function git.renameBranch(proc: ProcessService, dir: string, from: string, to: string): GitActionResult
	local chk = run(proc, dir, { "check-ref-format", "--branch", to })
	if not chk.ok then
		return { ok = false, error = errMessage(chk) }
	end
	local out = run(proc, dir, { "branch", "-m", "--", from, to })
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true, value = to }
end

function git.deleteBranch(proc: ProcessService, dir: string, name: string, force: boolean): GitActionResult
	local flag = if force then "-D" else "-d"
	local out = run(proc, dir, { "branch", flag, "--", name })
	if not out.ok then
		return { ok = false, error = errMessage(out) }
	end
	return { ok = true, value = name }
end

return git
