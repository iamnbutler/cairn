module

public import Cairn.Frame
public import Cairn.Input

/-! Typed document endpoints. A lease is a session-local generation in the
adapter's table. Display names and recovery hints never select a file. -/

@[expose] public section
namespace Cairn.Document

abbrev Lease := UInt64

inductive Scope where
  | window | application
deriving DecidableEq

structure Attempt where
  id : UInt64
  scope : Scope
deriving DecidableEq

structure Observation where
  lease : Lease
  bytes : Option ByteArray
deriving BEq

inductive Bootstrap where
  | new (name : String)
  | open (name : String) (observation : Observation)
  | recovered (hint : String) (bytes : ByteArray)
deriving BEq

inductive Failure where
  | owned (session : UInt64)
  | stale | busy | unaccepted | changed | unsafeFile | tooLarge
  | io (code : Int32)
  | uncertain | unsupported | stopped
deriving DecidableEq

inductive Choice where
  | save | discard
deriving DecidableEq

inductive FileOp where
  | reread | accept | recheck | write | promote | release | releaseUnsupported | releaseOversize
deriving DecidableEq

/-- The exact operation a response answers. No large payload retained by World. -/
inductive Target where
  | new | open
  | destination (current : Option Lease) (attempt : Option Attempt)
  | confirm (attempt : Attempt)
  | file (op : FileOp) (lease : Lease)
deriving DecidableEq

structure Key where
  id : UInt64
  target : Target
deriving DecidableEq

inductive Command where
  | new | open
  | destination (current : Option Lease) (attempt : Option Attempt) (suggestion : String)
  | confirm (attempt : Attempt) (name : String)
  | reread (lease : Lease)
  | accept (lease : Lease)
  | recheck (lease : Lease)
  | write (lease : Lease) (bytes : ByteArray)
  | promote (lease : Lease)
  | release (lease : Lease)
  | releaseUnsupported (lease : Lease)
  | releaseOversize (lease : Lease)
deriving BEq

def Command.target : Command → Target
  | .new => .new
  | .open => .open
  | .destination l a _ => .destination l a
  | .confirm a _ => .confirm a
  | .reread l => .file .reread l
  | .accept l => .file .accept l
  | .recheck l => .file .recheck l
  | .write l _ => .file .write l
  | .promote l => .file .promote l
  | .release l => .file .release l
  | .releaseUnsupported l => .file .releaseUnsupported l
  | .releaseOversize l => .file .releaseOversize l

structure Request where
  id : UInt64
  command : Command
deriving BEq

def Request.key (r : Request) : Key := ⟨r.id, r.command.target⟩

inductive Outcome where
  | spawned (session : UInt64)
  | staged (name : String) (observation : Observation)
  | observed (observation : Observation)
  | advanced (lease : Lease)
  | released
  | choice (choice : Choice)
  | cancelled
  | failed (failure : Failure)
deriving BEq

inductive Message where
  | bootstrap (seed : Bootstrap)
  | close (attempt : Attempt)
  | revoke (attempt : Attempt)
  | reply (key : Key) (result : Outcome)
  /-- Internal delivery only. Release this reservation without acting on the picker. -/
  | abandoned (lease : Lease)
deriving BEq

inductive Input where
  | input (event : Event)
  | document (message : Message)

structure Status where
  title : String
  edited : Bool
  binding : Option Lease := none
  /-- Increasing, positive ids. Repeating the same projection never reissues an id. -/
  requests : List Request := []
deriving BEq

structure Output where
  session : UInt64
  status : Status
  vote : Option (Attempt × CloseDecision)
  frame : Frame

structure Profile (S : Type) where
  receive : S → Message → S × List Effect
  present : S → Status
  decideClose : S → Attempt → CloseDecision

end Cairn.Document
