import Lake
open Lake DSL

package sheet where
  leanOptions := #[⟨`autoImplicit, false⟩, ⟨`relaxedAutoImplicit, false⟩,
    ⟨`weak.cairn.claims.scope, "sheet"⟩]

require cairn from "../../../lean"

@[default_target]
lean_lib Sheet where
  roots := #[`Sheet, `Sheet.Codec, `Sheet.Formula, `Sheet.Workbook]
  defaultFacets := #[LeanLib.staticFacet]

@[default_target]
lean_lib Worksheet where
  roots := #[`Worksheet.Files, `Worksheet.Model, `Worksheet.Objects, `Worksheet.FormulaBar, `Worksheet.Grid, `Worksheet.View, `Worksheet,
             `Worksheet.Interaction, `Worksheet.Recovery, `Worksheet.Document, `Worksheet.Abi]
  defaultFacets := #[LeanLib.staticFacet]

/-- Build examples separately so an app importing Sheet never links test data. -/
@[default_target]
lean_lib Checks where
  roots := #[`Checks, `Checks.Document, `Checks.Recovery, `Checks.Objects, `Checks.Codec, `Checks.Desktop, `Checks.Formula, `Checks.FormulaBar, `Checks.Grid, `Checks.Live, `Checks.Save, `Checks.Workbook,
             `Checks.Dispatch, `Checks.Requests, `Checks.Replay]

@[default_target]
lean_exe fuzz where
  root := `FuzzMain
