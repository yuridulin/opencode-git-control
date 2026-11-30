--!strict
-- Native Rune diff viewer pane (`ui.diffView`) with Split/Unified & Expand controls.

local ui = require("@opencode/ui")
local state = require("./state")

local viewDiff = {}

local HEADER = table.freeze({
	direction = "row",
	align = "center",
	gap = 6,
	px = 10,
	py = 6,
	fill = "bg-weak",
	border = "border-weak",
	borderSides = { 0, 0, 1, 0 },
})

local TITLE = table.freeze({
	size = 13,
	weight = "medium",
	color = "text-strong",
	truncate = true,
	noWrap = true,
})

local SUBTITLE = table.freeze({
	size = 11,
	color = "text-weaker",
	mono = true,
	truncate = true,
	noWrap = true,
})

function viewDiff.render(view: View, env: state.Env, sessionId: string, repo: state.RepoState): UiNode
	local active = repo.activeDiff
	local mode: DiffMode = env.DiffModeStore:Get()
	local expand: boolean = env.DiffExpandStore:Get()

	local fileIcon = if active then `file:{active.title}` else "open-file"
	local titleText = if active then active.title else ""
	local subtitleText = if active then active.subtitle else ""

	local modeItems: { UiSegmentedItem } = {
		{ id = "unified", icon = "unified", label = env.I18n:T("diff.unified") },
		{ id = "split", icon = "split", label = env.I18n:T("diff.split") },
	}

	local header = ui.frame(HEADER, {
		ui.icon(fileIcon, { size = 15 }),
		ui.col({ grow = 1, shrink = true, gap = 1 }, {
			ui.text(titleText, TITLE),
			ui.text(subtitleText, SUBTITLE),
		}),
		ui.segmented({
			items = modeItems,
			value = mode,
			onChange = view:Handler(function(ev)
				if ev.value == "split" or ev.value == "unified" then
					local nextMode: DiffMode = ev.value :: DiffMode
					env.DiffModeStore:Set(nextMode)
					env.Diff:SetMode(nextMode)
					state.notify(env)
				end
			end),
		}),
		ui.iconButton({
			icon = if expand then "collapse" else "expand",
			label = env.I18n:T(if expand then "diff.collapse" else "diff.expand"),
			help = env.I18n:T(if expand then "diff.collapse" else "diff.expand"),
			size = "small",
			pressed = expand,
			onPress = view:Handler(function()
				env.DiffExpandStore:Set(not expand)
				state.notify(env)
			end),
		}),
		ui.iconButton({
			icon = "open-file",
			label = env.I18n:T("diff.openFile"),
			help = env.I18n:T("diff.openFile"),
			size = "small",
			disabled = active == nil,
			onPress = view:Handler(function()
				if active then
					env.Workspace:OpenFile(sessionId, active.path)
				end
			end),
		}),
		ui.iconButton({
			icon = "close",
			label = env.I18n:T("diff.close"),
			help = env.I18n:T("diff.close"),
			size = "small",
			onPress = view:Handler(function()
				state.closeDiff(repo)
				state.notify(env)
			end),
		}),
	})

	local body: UiNode
	if repo.loadingDiff then
		body = ui.col({ grow = 1, center = true, gap = 8 }, {
			ui.loader(),
			ui.text(env.I18n:T("diff.loading"), { size = 12, color = "text-weak" }),
		})
	elseif active == nil then
		body = ui.col({ grow = 1, center = true }, {
			ui.text(env.I18n:T("empty.noDiff"), { size = 12, color = "text-weaker" }),
		})
	elseif active.binary then
		body = ui.col({ grow = 1, center = true, gap = 6 }, {
			ui.text(env.I18n:T("diff.binary"), { size = 13, color = "text-weak" }),
			ui.text(active.path, { size = 11, color = "text-weaker", mono = true }),
		})
	elseif active.doc == nil then
		body = ui.col({ grow = 1, center = true }, {
			ui.text(active.error or env.I18n:T("empty.noDiff"), { size = 12, color = "text-weak" }),
		})
	else
		body = ui.diffView({
			diff = active.doc,
			mode = mode,
			expand = expand,
			file = active.path,
			grow = 1,
			w = "full",
			h = "full",
		})
	end

	return ui.col({ grow = 1, w = "full", h = "full", fill = "bg-base", clip = true }, {
		header,
		body,
	})
end

return viewDiff
