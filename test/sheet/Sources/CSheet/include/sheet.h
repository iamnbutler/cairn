#pragma once
#include <stdint.h>
#include "cairn_lean.h"

cairn_obj *runtime_initialize_sheet_Worksheet_Abi(uint8_t builtin);
uint32_t worksheet_file_limit(uint32_t unused);
uint32_t worksheet_recovery_limit(uint32_t unused);
cairn_obj *worksheet_inspect(cairn_obj *bytes);
cairn_obj *worksheet_checkpoint(cairn_obj *state, uint64_t generation);
cairn_obj *worksheet_dark_frame(cairn_obj *state);
cairn_obj *worksheet_sample(uint32_t unused);
