/**
 * @file        kernel/xam/xam_ui_switch.cpp
 * @brief       The Switch's software keyboard applet for XamShowKeyboardUI
 *
 * @license     BSD 3-Clause License
 *              See LICENSE file in the project root for full license text.
 *
 * banjo-nx (2026-10-21): when the game opens the Xbox 360 keyboard (XShowKeyboardUI), the Switch's own keyboard
 * (the system's swkbd library applet, through libnx) is shown instead of the ImGui text box, which has no keys to
 * type with on the console. Kept apart from xam_ui.cpp so <switch.h> stays out of the XAM headers.
 */

#include <rex/platform.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

#include <rex/logging.h>
#include <rex/string.h>

#if REX_PLATFORM_SWITCH
#include <switch.h>

// Port 717 (FNV-NX v1.1, its 6b932cf: the hard freeze at the name entry): the renderer pauses its presents while the
// keyboard applet has the display (present.cpp, renut_keyboard_pause_present). Weak: a build without that renderer
// shows the keyboard as before.
extern "C" __attribute__((weak)) void RexSwitchKeyboardPausePresentation(bool) {}
#endif

namespace rex::kernel::xam {

// What became of one keyboard request (xam_ui.cpp).
enum class SwitchKeyboardResult { kAccepted, kCancelled, kUnavailable };

#if REX_PLATFORM_SWITCH

namespace {

// The Xbox 360 keyboard's flags that change the Switch keyboard (XDK xbox.h VKBD_*). The rest (the language sets,
// VKBD_HIGHLIGHT_TEXT, VKBD_SELECT_OK) have no Switch counterpart: the system's keyboard follows its own language.
constexpr uint32_t kVkbdLatinPhone = 0x00000008;
constexpr uint32_t kVkbdLatinIpAddress = 0x00000010;
constexpr uint32_t kVkbdLatinNumeric = 0x00000020;
constexpr uint32_t kVkbdLatinPassword = 0x00000080;

// swkbd draws a one-line field with the header and sub text only up to 32 characters; longer, it draws a box and
// shows neither (libnx swkbd.h, SwkbdTextDrawType).
constexpr uint32_t kLineDrawMax = 32;

// The press that closed the applet (A on OK, or plus) is often still held when the game has the controllers again;
// the game would take it as a new press (and could open the keyboard again). Waits until no button is held, at most
// this long.
constexpr auto kReleaseWait = std::chrono::milliseconds(1000);

void WaitForButtonsReleased() {
  PadState pad;
  padInitializeAny(&pad);
  const auto deadline = std::chrono::steady_clock::now() + kReleaseWait;
  while (std::chrono::steady_clock::now() < deadline) {
    padUpdate(&pad);
    if (padGetButtons(&pad) == 0) {
      return;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(16));
  }
}

/*
 * pes13-nx (2026-12-10): on the user's console the whole system falls (fatal in `hid`, 0x10801 = kernel
 * LimitReached) whenever swkbd opens, and the main log loses its last seconds. Before the applet is launched, the
 * memory of the system's pools (System is the one `hid` draws on) and this process's own limits are written to a
 * file of their own, closed right away so they survive the fatal: logs/swkbd_preflight.txt next to the NRO.
 */
}  // namespace

extern "C" char** __system_argv;
extern "C" int __system_argc;

uint64_t SwitchSystemPoolFree() {
  if (!envIsSyscallHinted(0x6F)) {  // svcGetSystemInfo: a forbidden SVC would kill the game
    return UINT64_MAX;
  }
  u64 total = 0, used = 0;
  if (R_FAILED(svcGetSystemInfo(&total, SystemInfoType_TotalPhysicalMemorySize, INVALID_HANDLE, 2)) ||
      R_FAILED(svcGetSystemInfo(&used, SystemInfoType_UsedPhysicalMemorySize, INVALID_HANDLE, 2)) || used > total) {
    return UINT64_MAX;
  }
  return total - used;
}

namespace {

void LogPreflight() {
  std::string text;
  char line[160];
  const auto add = [&](const char* s) { text += s; };
  std::snprintf(line, sizeof(line), "--- swkbd preflight, tick %llu\n",
                static_cast<unsigned long long>(armGetSystemTick()));
  add(line);
  if (envIsSyscallHinted(0x6F)) {  // svcGetSystemInfo: a forbidden SVC would kill the game
    static const char* const kPools[] = {"Application", "Applet", "System", "SystemUnsafe"};
    for (u64 pool = 0; pool < 4; ++pool) {
      u64 total = 0, used = 0;
      const Result r1 = svcGetSystemInfo(&total, SystemInfoType_TotalPhysicalMemorySize, INVALID_HANDLE, pool);
      const Result r2 = svcGetSystemInfo(&used, SystemInfoType_UsedPhysicalMemorySize, INVALID_HANDLE, pool);
      std::snprintf(line, sizeof(line), "pool %-12s total %10llu used %10llu free %10llu (rc %08X %08X)\n",
                    kPools[pool], static_cast<unsigned long long>(total), static_cast<unsigned long long>(used),
                    static_cast<unsigned long long>(total - used), r1, r2);
      add(line);
    }
  } else {
    add("svcGetSystemInfo (0x6F) not allowed: no pool figures\n");
  }
  u64 raw = 0;
  if (R_SUCCEEDED(svcGetInfo(&raw, InfoType_ResourceLimit, INVALID_HANDLE, 0)) && raw) {
    const Handle limit = static_cast<Handle>(raw);
    static const char* const kRes[] = {"Memory", "Threads", "Events", "TransferMemories", "Sessions"};
    for (int r = 0; r < 5; ++r) {
      s64 now = 0, cap = 0;
      svcGetResourceLimitCurrentValue(&now, limit, static_cast<LimitableResource>(r));
      svcGetResourceLimitLimitValue(&cap, limit, static_cast<LimitableResource>(r));
      std::snprintf(line, sizeof(line), "own limit %-16s used %lld / cap %lld\n", kRes[r],
                    static_cast<long long>(now), static_cast<long long>(cap));
      add(line);
    }
    svcCloseHandle(limit);
  } else {
    add("own resource limit: not readable\n");
  }
  const u64 aruid = appletGetAppletResourceUserId();
  std::snprintf(line, sizeof(line), "applet type %d, ARUID %llu, operation mode %d\n",
                static_cast<int>(appletGetAppletType()), static_cast<unsigned long long>(aruid),
                static_cast<int>(appletGetOperationMode()));
  add(line);

  REXKRNL_INFO("Switch keyboard preflight:\n{}", text);
  std::string path = "logs/swkbd_preflight.txt";
  if (__system_argc > 0 && __system_argv && __system_argv[0]) {
    const std::string nro = __system_argv[0];
    const size_t slash = nro.rfind('/');
    if (slash != std::string::npos) {
      path = nro.substr(0, slash + 1) + path;
    }
  }
  if (FILE* f = std::fopen(path.c_str(), "ab")) {
    std::fwrite(text.data(), 1, text.size(), f);
    std::fclose(f);
  }
}

}  // namespace

// Shows the keyboard and waits for the player (the caller's thread blocks until the applet closes: the kernel's
// dispatch thread, a host thread that holds no lock, while the game keeps running as on the 360). max_chars is the
// most UTF-16 units the game's buffer takes without its terminator (1 or more). out_text is set when accepted.
SwitchKeyboardResult ShowSwitchKeyboard(const std::u16string& title, const std::u16string& description,
                                        const std::u16string& default_text, uint32_t flags, uint32_t max_chars,
                                        std::u16string& out_text) {
  SwkbdConfig kbd;
  Result rc = swkbdCreate(&kbd, 0);
  if (R_FAILED(rc)) {
    REXKRNL_WARN("Switch keyboard: swkbdCreate failed (0x{:08X})", rc);
    return SwitchKeyboardResult::kUnavailable;
  }
  // QWERTY (the system's language variant), cursor at the end, blurred game behind it.
  swkbdConfigMakePresetDefault(&kbd);
  if (flags & (kVkbdLatinNumeric | kVkbdLatinPhone | kVkbdLatinIpAddress)) {
    swkbdConfigSetType(&kbd, SwkbdType_NumPad);
    if (flags & kVkbdLatinIpAddress) {
      swkbdConfigSetLeftOptionalSymbolKey(&kbd, ".");
    }
  }
  if (flags & kVkbdLatinPassword) {
    swkbdConfigSetPasswordFlag(&kbd, 1);
  }
  // One line, as the 360's keyboard (the preset allows newlines).
  swkbdConfigSetReturnButtonFlag(&kbd, 0);
  swkbdConfigSetStringLenMax(&kbd, max_chars);

  const std::string title8 = rex::string::to_utf8(title);
  const std::string description8 = rex::string::to_utf8(description);
  const std::string default8 = rex::string::to_utf8(default_text);
  if (max_chars <= kLineDrawMax) {
    swkbdConfigSetTextDrawType(&kbd, SwkbdTextDrawType_Line);
    swkbdConfigSetHeaderText(&kbd, title8.c_str());
    swkbdConfigSetSubText(&kbd, description8.c_str());
  } else {
    swkbdConfigSetTextDrawType(&kbd, SwkbdTextDrawType_Box);
  }
  // Shown in the empty field (a box has no header): the title, or the description when there is none.
  swkbdConfigSetGuideText(&kbd, (title8.empty() ? description8 : title8).c_str());
  swkbdConfigSetInitialText(&kbd, default8.c_str());

  // UTF-8 takes at most 3 bytes per UTF-16 unit (4 per surrogate pair), and swkbd stops at max_chars units.
  std::vector<char> text(size_t(max_chars) * 4 + 1, '\0');
  LogPreflight();
  RexSwitchKeyboardPausePresentation(true);  // port 717
  REXKRNL_INFO("Switch keyboard: shown (flags {:08X}, at most {} characters)", flags, max_chars);
  rc = swkbdShow(&kbd, text.data(), text.size());
  swkbdClose(&kbd);
  RexSwitchKeyboardPausePresentation(false);  // port 717
  WaitForButtonsReleased();
  if (R_FAILED(rc)) {
    // The player's cancel closes the applet with a non-zero result, which libnx returns
    // as LibAppletBadExit; so does an applet that ended abnormally. Anything else: it could not be shown.
    if (rc == MAKERESULT(Module_Libnx, LibnxError_LibAppletBadExit)) {
      REXKRNL_INFO("Switch keyboard: cancelled");
      return SwitchKeyboardResult::kCancelled;
    }
    REXKRNL_WARN("Switch keyboard: swkbdShow failed (0x{:08X})", rc);
    return SwitchKeyboardResult::kUnavailable;
  }
  text.back() = '\0';
  out_text = rex::string::to_utf16(text.data());
  REXKRNL_INFO("Switch keyboard: accepted ({} characters)", out_text.size());
  return SwitchKeyboardResult::kAccepted;
}

#else

SwitchKeyboardResult ShowSwitchKeyboard(const std::u16string&, const std::u16string&, const std::u16string&,
                                        uint32_t, uint32_t, std::u16string&) {
  return SwitchKeyboardResult::kUnavailable;
}

#endif  // REX_PLATFORM_SWITCH

}  // namespace rex::kernel::xam
