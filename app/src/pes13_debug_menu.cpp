// pes13-nx (2026-12-11): the debug rows of the game menu (A+B+X+Y+L+R on the Switch, F8 on the PC), for trying
// variants in one console session instead of a build or a restart per variant (the user's method in ttt2-nx).
// Hidden unless pes13_debug_menu = true in katamari.toml (read when the menu is first opened). Every row is live except
// where it says otherwise:
//   - deadpool_edram_inherit_view_sync, dmc_renut_view_sync_write_seq, pes13_kit_readback: read again by the renderer
//     (banjo_renut_tuning.cpp's PesLiveSwitchesFrame clears the draw switch table when one changes).
//   - pes13_debug_skip_ps / _group: leave out the draws of the k-th pixel shader seen since the key was set (draw.cpp);
//     the log says its hash. Session only: never written to the file.
//   - switch_software_keyboard_min_system_free: the System pool's free bytes swkbd needs (xam_ui.cpp, read per call).
#include "game_menu.h"

#include <rex/cvar.h>

#include <string>
#include <vector>

REXCVAR_DEFINE_BOOL(pes13_debug_menu, false, "PES13",
                    "The game menu's Settings tab shows the debug rows (live renderer switches, the pixel shader skip, "
                    "the software keyboard's memory threshold). Read when the menu is first opened");

namespace {

using Setting = blur::GameMenuDialog::Setting;
using Choice = blur::GameMenuDialog::Choice;

Choice C(std::string label, std::string raw) {
  std::string toml = raw;
  return {std::move(label), std::move(raw), std::move(toml)};
}

void AddRow(std::vector<Setting>& rows, std::string key, std::string label, std::string help,
            std::vector<Choice> choices, int default_choice, bool session_only = false, bool debug_prefix = true) {
  if (!rex::cvar::GetFlagInfo(key))
    return;  // not in this build
  Setting s;
  s.key = std::move(key);
  s.label = debug_prefix ? ("[DEBUG] " + label) : std::move(label);
  s.help = std::move(help);
  s.choices = std::move(choices);
  s.default_choice = default_choice;
  s.always_in_file = false;  // written only when not the default
  s.session_only = session_only;
  rows.push_back(std::move(s));
}

void DebugRows(std::vector<Setting>& rows, int /*language_row*/, const std::string& /*file*/) {
  const std::vector<Choice> off_on = {C("Off", "false"), C("On", "true")};
  const std::vector<Choice> on_off = {C("On", "true"), C("Off", "false")};
  AddRow(rows, "banjo_show_fps", "Show FPS",
         "Show the on-screen FPS counter overlay in the top-left corner. Live.",
         off_on, 0, /*session_only=*/false, /*debug_prefix=*/false);
  if (!REXCVAR_GET(pes13_debug_menu))
    return;
  AddRow(rows, "deadpool_edram_inherit_view_sync", "Inherit EDRAM in view",
         "A resolve through an EDRAM view inherits pixels written by another view first (deadpool-nx). "
         "Removes 'Resolve through a view' warnings. Live.",
         off_on, 0);
  AddRow(rows, "dmc_renut_view_sync_write_seq", "View by last write",
         "Sync EDRAM view from the last-written alias instead of the last-bound one (dmc_devil-nx). Live.",
         off_on, 0);
  AddRow(rows, "pes13_offscreen_scale", "1x atlas and shadows",
         "Keep non-screen-shaped targets (shadows, crowd atlas) at shadow scale (1x). "
         "Off: clipped shadows and empty stands at 1080p. Live.",
         on_off, 0);
  AddRow(rows, "pes13_kit_readback", "Kit readback",
         "Read back resolves that PES copies on the CPU (distant player LOD kit textures). "
         "Off: distant players become invisible. Live.",
         on_off, 0);
  {
    std::vector<Choice> k = {C("Off", "0")};
    for (int i = 1; i <= 400; ++i)
      k.push_back(C(std::to_string(i), std::to_string(i)));
    AddRow(rows, "pes13_debug_skip_ps", "Skip PS #",
           "Skip draws of the Nth pixel shader seen since enabled (1 = first). Useful to isolate overlays or HUD; "
           "the log prints its hash. Session only.",
           std::move(k), 0, /*session_only=*/true);
  }
  AddRow(rows, "pes13_debug_skip_ps_group", "Skip 10 PS",
         "Skip PS # skips ten shaders at once (N to N+9) to narrow down a group faster. Session only.",
         off_on, 0, /*session_only=*/true);
  AddRow(rows, "switch_software_keyboard_min_system_free", "Min System memory for swkbd",
         "Free bytes required in the System pool to open the Switch software keyboard; otherwise uses the built-in one. "
         "0: always system; 999999999: always built-in.",
         {C("3800000", "3800000"), C("3500000", "3500000"), C("0", "0"), C("999999999", "999999999")}, 0);
}

struct Register {
  Register() { blur::SetGameMenuRows(&DebugRows); }
} g_register;

}  // namespace
