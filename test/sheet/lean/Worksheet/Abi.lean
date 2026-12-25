module

public import Worksheet

@[expose] public section

namespace Sheet.Desktop
open Cairn

/-- Core Text metrics in the running app. -/
def cfg : Runtime.Config := { metrics := TextMetrics.host }

@[export cairn_app_init]
def appInit (w h scalePercent : UInt32) : Runtime.State Model :=
  Runtime.initState app cfg w h scalePercent

@[export cairn_app_step]
def appStep (s : Runtime.State Model) (events : ByteArray) : Runtime.State Model :=
  Runtime.stepBytesWithMenuKeys app cfg Frame.boundary s events

@[export cairn_app_frame]
def appFrame (s : Runtime.State Model) : ByteArray := Runtime.frameBytes Frame.boundary s

end Sheet.Desktop
