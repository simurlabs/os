-- The debugger (ADR 0235): LLDB for C, C++, Rust and Zig (lldb-dap, from
-- the lldb package), Delve for Go (dlv) and debugpy for Python, each
-- wired only when it is installed. Rust, C/C++ and Go bring theirs from
-- the Simurvan menu's Install section; debugpy is on every machine.
local M = {}
local langs = require("simurvan.languages")

local function program()
  local guess = vim.fn.getcwd() .. "/"
  local cargo = vim.fn.getcwd() .. "/target/debug/" .. vim.fn.fnamemodify(vim.fn.getcwd(), ":t")
  if vim.uv.fs_stat(cargo) then
    guess = cargo
  end
  return vim.fn.input({ prompt = "Program to debug: ", default = guess, completion = "file" })
end

local function args()
  local line = vim.fn.input({ prompt = "Arguments: " })
  return vim.split(line, " ", { trimempty = true })
end

function M.setup()
  local dap = require("dap")
  local sign = vim.fn.sign_define
  sign("DapBreakpoint", { text = "●", texthl = "DapBreakpoint" })
  sign("DapBreakpointCondition", { text = "◆", texthl = "DapBreakpointCondition" })
  sign("DapBreakpointRejected", { text = "○", texthl = "DapBreakpointRejected" })
  sign("DapLogPoint", { text = "◉", texthl = "DapLogPoint" })
  sign("DapStopped", { text = "▶", texthl = "DapStopped", linehl = "DapStoppedLine" })

  M.adapters = {}
  if langs.has("lldb-dap") then
    dap.adapters.lldb = { type = "executable", command = "lldb-dap", name = "lldb" }
    local launch = {
      name = "Run a program",
      type = "lldb",
      request = "launch",
      program = program,
      args = args,
      cwd = "${workspaceFolder}",
      stopOnEntry = false,
    }
    for _, ft in ipairs({ "c", "cpp", "rust", "zig" }) do
      dap.configurations[ft] = { launch }
    end
    M.adapters[#M.adapters + 1] = "lldb"
  end
  if langs.has("dlv") then
    dap.adapters.delve = function(callback, config)
      if config.mode == "remote" and config.request == "attach" then
        callback({ type = "server", host = config.host or "127.0.0.1", port = config.port or "38697" })
      else
        callback({
          type = "server",
          port = "${port}",
          executable = { command = "dlv", args = { "dap", "-l", "127.0.0.1:${port}" } },
        })
      end
    end
    dap.configurations.go = {
      { type = "delve", name = "Debug this file", request = "launch", program = "${file}" },
      { type = "delve", name = "Debug this package", request = "launch", program = "${fileDirname}" },
      { type = "delve", name = "Debug the tests here", request = "launch", mode = "test", program = "${fileDirname}" },
    }
    M.adapters[#M.adapters + 1] = "delve"
  end
  -- debugpy is a system package. Keep project Python settings out of the adapter.
  local adapter_python = "/usr/bin/python3"
  if langs.has(adapter_python) and vim.system({ adapter_python, "-I", "-c", "import debugpy" }):wait().code == 0 then
    dap.adapters.python = { type = "executable", command = adapter_python, args = { "-I", "-m", "debugpy.adapter" } }
    local python = langs.has("python3") and "python3" or (langs.has("python") and "python" or adapter_python)
    dap.configurations.python = {
      {
        type = "python",
        request = "launch",
        name = "Run this file",
        program = "${file}",
        justMyCode = false,
        pythonPath = function()
          local venv = vim.env.VIRTUAL_ENV or (vim.fn.getcwd() .. "/.venv")
          local bin = venv .. "/bin/python"
          return vim.fn.executable(bin) == 1 and bin or python
        end,
      },
    }
    M.adapters[#M.adapters + 1] = "debugpy"
  end
end

return M
