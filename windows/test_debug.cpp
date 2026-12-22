// Verify the CodeView line table by stopping in the Windows hello fixture.
#include <windows.h>
#include <dbghelp.h>
#include <dbgeng.h>
#include <wrl/client.h>
#include <cstdio>
#include <cstdlib>

using Microsoft::WRL::ComPtr;

#define CHECK(expr)                                                            \
  do {                                                                         \
    HRESULT hr = (expr);                                                       \
    if (hr != S_OK) {                                                          \
      std::fprintf(stderr, "%s returned %#lx\n", #expr, hr);                  \
      return 1;                                                                \
    }                                                                          \
  } while (false)

int main(int argc, char **argv) {
  if (argc != 4)
    return 2;
  ComPtr<IDebugClient> client;
  CHECK(DebugCreate(__uuidof(IDebugClient), &client));
  ComPtr<IDebugControl> control;
  ComPtr<IDebugSymbols> symbols;
  ComPtr<IDebugRegisters> regs;
  CHECK(client.As(&control));
  CHECK(client.As(&symbols));
  CHECK(client.As(&regs));
  CHECK(symbols->SetSymbolPath("."));
  CHECK(symbols->AddSymbolOptions(SYMOPT_LOAD_LINES));
  CHECK(control->AddEngineOptions(DEBUG_ENGOPT_INITIAL_BREAK));
  CHECK(client->CreateProcess(0, argv[1], DEBUG_ONLY_THIS_PROCESS));
  CHECK(control->WaitForEvent(0, 30000));
  CHECK(symbols->Reload("/f debug_hello.exe"));
  ULONG64 address = 0;
  const ULONG line = std::strtoul(argv[3], nullptr, 10);
  CHECK(symbols->GetOffsetByLine(line, argv[2], &address));
  ComPtr<IDebugBreakpoint> bp;
  CHECK(control->AddBreakpoint(DEBUG_BREAKPOINT_CODE, DEBUG_ANY_ID, &bp));
  CHECK(bp->SetOffset(address));
  CHECK(bp->AddFlags(DEBUG_BREAKPOINT_ENABLED));
  CHECK(control->SetExecutionStatus(DEBUG_STATUS_GO));
  CHECK(control->WaitForEvent(0, 30000));
  ULONG64 ip = 0;
  CHECK(regs->GetInstructionOffset(&ip));
  ULONG actual = 0;
  char file[MAX_PATH];
  CHECK(symbols->GetLineByOffset(ip, &actual, file, sizeof(file), nullptr, nullptr));
  std::printf("Stopped at %s:%lu\n", file, actual);
  if (ip != address || actual != line)
    return 1;
  CHECK(control->RemoveBreakpoint(bp.Get()));
  CHECK(control->SetExecutionStatus(DEBUG_STATUS_STEP_INTO));
  CHECK(control->WaitForEvent(0, 30000));
  CHECK(regs->GetInstructionOffset(&ip));
  if (ip == address)
    return 1;
  CHECK(client->EndSession(DEBUG_END_ACTIVE_TERMINATE));
  std::puts("Windows debugger breakpoint and instruction step passed.");
}
