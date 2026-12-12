// solnix illumos stub platform for starship-battery.  illumos has no battery sysfs/ioctl this
// crate knows, and WezTerm only uses battery status for an optional status-bar indicator, so
// this reports NO batteries: Manager::new succeeds, its iterator yields nothing, and the Device
// type is never constructed (its trait methods are unreachable).  This keeps the crate's public
// API intact on illumos without implementing real battery probing.
use crate::platform::traits::{BatteryDevice, BatteryIterator, BatteryManager};
use crate::units::{
    ElectricPotential, Energy, Power, Ratio, ThermodynamicTemperature, Time,
};
use crate::{Result, State, Technology};
use std::rc::Rc;

#[derive(Debug)]
pub struct StubManager;

#[derive(Debug)]
pub struct StubIterator;

#[derive(Debug)]
pub struct StubDevice;

impl BatteryManager for StubManager {
    type Iterator = StubIterator;

    fn new() -> Result<Self> {
        Ok(StubManager)
    }

    fn refresh(&self, _battery: &mut StubDevice) -> Result<()> {
        // Unreachable: no device is ever yielded on illumos.
        Ok(())
    }
}

impl BatteryIterator for StubIterator {
    type Manager = StubManager;
    type Device = StubDevice;

    fn new(_manager: Rc<Self::Manager>) -> Result<Self> {
        Ok(StubIterator)
    }
}

impl Iterator for StubIterator {
    type Item = Result<StubDevice>;

    fn next(&mut self) -> Option<Self::Item> {
        // No batteries are reported on illumos.
        None
    }
}

// StubDevice is never constructed (the iterator yields nothing), so every accessor is
// unreachable; they exist only to satisfy the BatteryDevice trait bound.
impl BatteryDevice for StubDevice {
    fn energy(&self) -> Energy {
        unreachable!()
    }
    fn energy_full(&self) -> Energy {
        unreachable!()
    }
    fn energy_full_design(&self) -> Energy {
        unreachable!()
    }
    fn energy_rate(&self) -> Power {
        unreachable!()
    }
    fn state(&self) -> State {
        unreachable!()
    }
    fn voltage(&self) -> ElectricPotential {
        unreachable!()
    }
    fn temperature(&self) -> Option<ThermodynamicTemperature> {
        None
    }
    fn vendor(&self) -> Option<&str> {
        None
    }
    fn model(&self) -> Option<&str> {
        None
    }
    fn serial_number(&self) -> Option<&str> {
        None
    }
    fn technology(&self) -> Technology {
        unreachable!()
    }
    fn cycle_count(&self) -> Option<u32> {
        None
    }
    fn time_to_full(&self) -> Option<Time> {
        None
    }
    fn time_to_empty(&self) -> Option<Time> {
        None
    }
}
