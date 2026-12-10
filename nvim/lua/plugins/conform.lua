local pr = { "biome", "prettier", stop_after_first = true }

local function format()
	require("conform").format({ async = true })
end

return {
	"stevearc/conform.nvim",
	lazy = false, -- formatexpr (gq) is used constantly; load once at startup
	keys = {
		-- Whole-buffer format; `gq{motion}` also formats via conform (formatexpr below)
		{ "<leader>F", format, mode = { "n", "x" }, desc = "Format buffer" },
		{ "\\f", format, mode = { "n", "x" }, desc = "Format buffer" },
	},
	-- This will provide type hinting with LuaLS
	---@module "conform"
	---@type conform.setupOpts
	opts = {
		-- Define your formatters
		formatters_by_ft = {
			-- simple
			-- json = { "jq" },
			-- toml = { "taplo" },
			-- scala = { "fallback" },
			fish = { "fish_indent" },
			lua = { "stylua" },
			nickel = { "nickel" },
			proto = { "buf" },
			python = { "ruff_organize_imports", "ruff_format" },
			rust = { "rustfmt" },
			sh = { "shfmt" },
			templ = { "templ" },
			-- prettier
			javascript = pr,
			javascriptreact = pr,
			typescript = pr,
			typescriptreact = pr,
			vue = pr,
			css = pr,
			scss = pr,
			less = pr,
			html = pr,
			json = pr,
			jsonc = pr,
			yaml = pr,
			handlebars = pr,
			-- custom
			go = { "gotgtfmt", "gofumpt", "gofmt", stop_after_first = true },
			-- all
			-- ["*"] = { "codespell" },
		},
		-- Set default options
		default_format_opts = {
			lsp_format = "fallback",
		},
		-- Set up format-on-save
		format_after_save = {
			async = true,
			lsp_format = "fallback",
			timeout_ms = 5000,
		},
		formatters = {
			gotgtfmt = {
				command = "gotgtfmt",
				args = { "-" },
				stdin = true,
			},
			prettier = {
				append_args = { "--print-width", "120" },
				options = {
					ft_parsers = {
						javascript = "babel",
						javascriptreact = "babel",
						typescript = "typescript",
						typescriptreact = "typescript",
						vue = "vue",
						css = "css",
						scss = "scss",
						less = "less",
						html = "html",
						json = "json",
						jsonc = "json",
						yaml = "yaml",
						markdown = "markdown",
						["markdown.mdx"] = "mdx",
						graphql = "graphql",
						handlebars = "glimmer",
					},
				},
			},
		},
	},
	config = function(_, opts)
		local conform = require("conform")
		conform.setup(opts)
		-- 0.13: expr options accept Lua functions, so reference it directly (no v:lua string eval)
		vim.o.formatexpr = conform.formatexpr
	end,
}
