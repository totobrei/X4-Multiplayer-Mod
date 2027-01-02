//! The queued and running task vectors used by GetBuildTasks.

/// Pointer to the two task vectors on a container.
pub const TASKS: usize = 0xa68;
/// Size of each vector.
pub const TASK_STRIDE: usize = 0x18;
/// Queued and in progress.
pub const TASK_LISTS: u32 = 2;
/// Largest accepted vector.
pub const TASK_MAX: u32 = 4096;
/// The list byte of a record that carries the task's mark (old records: the place alone).
pub const TASK_MARKED: u32 = 0x80;
/// A shared cancellation also carries the last step whose queue the sender saw.
pub const TASK_OBSERVED: u32 = 0x40;
/// A shared cancellation carries its rank and matching count in the old position word.
pub const TASK_RANKED: u32 = 0x20;
