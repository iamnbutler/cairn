module

public import Worksheet.Document

@[expose] public section

namespace Sheet.Desktop
open Cairn

/-- Core Text metrics in the running app. -/
def cfg : Runtime.Config := { metrics := TextMetrics.host }

@[export worksheet_file_limit]
def fileLimit (_ : UInt32) : UInt32 := Workbook.maxFileBytes.toUInt32

@[export cairn_app_init]
def appInit (w h scalePercent : UInt32) : Document.Session Model :=
  Runtime.initDocument (documentApp cfg) cfg w h scalePercent

@[export cairn_app_step]
def appStep (s : Document.Session Model) (events : ByteArray) : Document.Session Model :=
  Client.step cfg s events

@[export cairn_app_frame]
def appFrame (s : Document.Session Model) : ByteArray := Runtime.documentFrameBytes Client.profile s

end Sheet.Desktop
