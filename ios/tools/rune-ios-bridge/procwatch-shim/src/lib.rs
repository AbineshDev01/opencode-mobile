//! iOS has no Rune desktop process monitor; keep only its accounting API.
pub struct Gauge;
impl Gauge { pub const fn heap(_: &str) -> Self { Self } }
pub struct Lease;
impl Lease {
    pub const fn empty(_: &'static Gauge) -> Self { Self }
    pub fn set(&mut self, _: usize) {}
}
