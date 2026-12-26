module

public import Cairn.Document.Types
public import Cairn.Frame.Events

/-! CADE and CADF v1. Share the existing record codecs without extending their
tag spaces. The final CADF section uses the normal optimized CAFR encoder. -/

@[expose] public section
namespace Cairn.Document
open Wire

def eventHeader : List UInt8 := [67,65,68,69,1,0,0,0]
def frameHeader : List UInt8 := [67,65,68,70,1,0,0,0]

namespace Write
open Enc

def token (x : UInt64) := u64 x.toNat

def opt {α : Type} (put : α → List UInt8) : Option α → List UInt8
  | none => [0]
  | some x => 1 :: put x

def attempt (a : Attempt) := token a.id ++ bool (a.scope == .application)

def observation (o : Observation) := token o.lease ++ opt bytes o.bytes

def bootstrap : Bootstrap → List UInt8
  | .new n => 0 :: str n
  | .open n o => 1 :: str n ++ observation o
  | .recovered n b => 2 :: str n ++ bytes b

def failure : Failure → List UInt8
  | .owned s => 0 :: token s
  | .stale => [1]
  | .busy => [2]
  | .unaccepted => [3]
  | .changed => [4]
  | .unsafeFile => [5]
  | .tooLarge => [6]
  | .io c => 7 :: u32 c.toUInt32.toNat
  | .uncertain => [8]
  | .unsupported => [9]
  | .stopped => [10]

def outcome : Outcome → List UInt8
  | .spawned s => 0 :: token s
  | .staged n o => 1 :: str n ++ observation o
  | .observed o => 2 :: observation o
  | .advanced l => 3 :: token l
  | .released => [4]
  | .choice c => 5 :: bool (c == .discard)
  | .cancelled => [6]
  | .failed f => 7 :: failure f

def fileCode : FileOp → UInt8
  | .reread => 4 | .accept => 5 | .recheck => 6 | .write => 7 | .promote => 8 | .release => 9
  | .releaseUnsupported => 10 | .releaseOversize => 11

def target : Target → List UInt8
  | .new => [0]
  | .open => [1]
  | .destination l a => 2 :: opt token l ++ opt attempt a
  | .confirm a => 3 :: attempt a
  | .file f l => fileCode f :: token l

def key (k : Key) := token k.id ++ target k.target

def input : Input → List UInt8
  | .input e => 0 :: event e
  | .document (.bootstrap s) => 1 :: bootstrap s
  | .document (.close a) => 2 :: attempt a
  | .document (.revoke a) => 3 :: attempt a
  | .document (.reply k o) => 4 :: key k ++ outcome o
  | .document (.abandoned _) => [255] -- never on the wire

def batch (session : UInt64) (xs : List Input) :=
  eventHeader ++ token session ++ u32 xs.length ++ xs.flatMap input

def payload : Command → List UInt8
  | .destination _ _ n | .confirm _ n => str n
  | .write _ b => bytes b
  | _ => []

def request (r : Request) := key r.key ++ payload r.command

def vote (v : Attempt × CloseDecision) := attempt v.1 ++ [Wire.CloseDecision.code v.2]

def header (o : Output) :=
  frameHeader ++ token o.session ++ str o.status.title ++ bool o.status.edited ++
    opt token o.status.binding ++ opt vote o.vote ++ u32 o.status.requests.length

end Write

namespace Read
open Dec

def token : Dec UInt64 := do return (← u64).toUInt64

def opt {α : Type} (get : Dec α) : Dec (Option α) := do
  if ← bool then return some (← get) else return none

def attempt : Dec Attempt := do
  let i ← token
  return ⟨i, if ← bool then .application else .window⟩

def observation : Dec Observation := do return ⟨← token, ← opt bytes⟩

def bootstrap : Dec Bootstrap := do
  match ← byte with
  | 0 => return .new (← str)
  | 1 => return .open (← str) (← observation)
  | 2 => return .recovered (← str) (← bytes)
  | _ => fail

def failure : Dec Failure := do
  match ← byte with
  | 0 => return .owned (← token)
  | 1 => return .stale
  | 2 => return .busy
  | 3 => return .unaccepted
  | 4 => return .changed
  | 5 => return .unsafeFile
  | 6 => return .tooLarge
  | 7 => return .io (← u32).toUInt32.toInt32
  | 8 => return .uncertain
  | 9 => return .unsupported
  | 10 => return .stopped
  | _ => fail

def outcome : Dec Outcome := do
  match ← byte with
  | 0 => return .spawned (← token)
  | 1 => return .staged (← str) (← observation)
  | 2 => return .observed (← observation)
  | 3 => return .advanced (← token)
  | 4 => return .released
  | 5 => return .choice (if ← bool then .discard else .save)
  | 6 => return .cancelled
  | 7 => return .failed (← failure)
  | _ => fail

def target : Dec Target := do
  match ← byte with
  | 0 => return .new
  | 1 => return .open
  | 2 => return .destination (← opt token) (← opt attempt)
  | 3 => return .confirm (← attempt)
  | 4 => return .file .reread (← token)
  | 5 => return .file .accept (← token)
  | 6 => return .file .recheck (← token)
  | 7 => return .file .write (← token)
  | 8 => return .file .promote (← token)
  | 9 => return .file .release (← token)
  | 10 => return .file .releaseUnsupported (← token)
  | 11 => return .file .releaseOversize (← token)
  | _ => fail

def key : Dec Key := do return ⟨← token, ← target⟩

/-- Require the canonical v2 spelling here, including reserved fields that
the ordinary legacy decoder skips. Never change legacy admission. -/
def ordinary : Dec Event := fun bs => do
  let (e, rest) ← event bs
  guard (bs.take (Enc.event e).length == Enc.event e)
  return (e, rest)

def input : Dec Input := do
  match ← byte with
  | 0 => return .input (← ordinary)
  | 1 => return .document (.bootstrap (← bootstrap))
  | 2 => return .document (.close (← attempt))
  | 3 => return .document (.revoke (← attempt))
  | 4 => return .document (.reply (← key) (← outcome))
  | _ => fail

def batch : Dec (UInt64 × List Input) := do
  expect eventHeader
  return (← token, ← count input (← u32))

def command : Target → Dec Command
  | .new => pure .new
  | .open => pure .open
  | .destination l a => do return .destination l a (← str)
  | .confirm a => do return .confirm a (← str)
  | .file .reread l => pure (.reread l)
  | .file .accept l => pure (.accept l)
  | .file .recheck l => pure (.recheck l)
  | .file .write l => do return .write l (← bytes)
  | .file .promote l => pure (.promote l)
  | .file .release l => pure (.release l)
  | .file .releaseUnsupported l => pure (.releaseUnsupported l)
  | .file .releaseOversize l => pure (.releaseOversize l)

def request : Dec Request := do
  let k ← key
  return ⟨k.id, ← command k.target⟩

def vote : Dec (Attempt × CloseDecision) := do
  let a ← attempt
  match ← byte with
  | 1 => return (a, .wait)
  | 2 => return (a, .decline)
  | 3 => return (a, .accept)
  | _ => fail

def output : Dec Output := do
  expect Document.frameHeader
  let s ← token
  let title ← str
  let edited ← bool
  let binding ← opt token
  let v ← opt vote
  let requests ← count request (← u32)
  let (none, frame) ← frameWithClose | fail
  return ⟨s, ⟨title, edited, binding, requests⟩, v, frame⟩

end Read

def encodeBatch (id : UInt64) (xs : List Input) : ByteArray := ⟨(Write.batch id xs).toArray⟩

def decodeBatch (b : ByteArray) := Dec.run Read.batch b.data.toList

def encodeRequests (b : ByteArray) (rs : List Request) : ByteArray :=
  ⟨(b.data.toList ++ rs.flatMap Write.request).toArray⟩

def putRequest (b : ByteArray) (r : Request) : ByteArray :=
  let k := b ++ (⟨(Write.key r.key).toArray⟩ : ByteArray)
  match r.command with
  | .destination _ _ n | .confirm _ n => Put.str k n
  | .write _ bs => Put.bytes k bs
  | _ => k

theorem putRequest_data (b : ByteArray) (r : Request) :
    (putRequest b r).data.toList = b.data.toList ++ Write.request r := by
  rcases r with ⟨i,c⟩
  cases c <;> simp only [putRequest, Write.request, Write.payload, Put.str_data, Put.bytes_data,
    ByteArray.data_append, Array.toList_append, List.append_assoc, List.append_nil] <;> rfl

def putRequests (b : ByteArray) (rs : List Request) := rs.foldl putRequest b

theorem putRequests_data (b : ByteArray) (rs : List Request) :
    (putRequests b rs).data.toList = b.data.toList ++ rs.flatMap Write.request := by
  unfold putRequests
  induction rs generalizing b with
  | nil => simp only [List.foldl_nil, List.flatMap_nil, List.append_nil]
  | cons r rs ih =>
    simp only [List.foldl_cons, ih, putRequest_data, List.flatMap_cons, List.append_assoc]

@[csimp] theorem encodeRequests_eq_put : encodeRequests = putRequests := by
  funext b rs
  simp only [encodeRequests, ← putRequests_data b rs, Array.toArray_toList]

def encodeOutput (o : Output) : ByteArray :=
  encodeRequests ⟨(Write.header o).toArray⟩ o.status.requests ++ encodeFrame o.frame

def decodeOutput (b : ByteArray) := Dec.run Read.output b.data.toList

end Cairn.Document
