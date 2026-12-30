    target_os = "illumos" => {
        use crate::collection::DataCollector;

        /// Returns the I/O counters of each mounted disk, keyed as the disk table looks them up: a ZFS
        /// dataset by its whole name (`rpool/var/log` and `rpool/var/svc/log` would collide on their last
        /// component), a device by the last component of its path. sysinfo's illumos backend reads a
        /// device's kstat I/O record, and a dataset's logical bytes from its file system's vopstats.
        pub fn get_io_usage(collector: &DataCollector) -> anyhow::Result<IoHarvest> {
            Ok(collector
                .sys
                .disks
                .iter()
                .map(|disk| {
                    let usage = disk.usage();
                    let name = disk.name().to_string_lossy();
                    let key = if name.starts_with('/') {
                        name.split('/').next_back().unwrap_or_default()
                    } else {
                        &name
                    };
                    (
                        key.to_string(),
                        Some(IoData {
                            read_bytes: usage.total_read_bytes,
                            write_bytes: usage.total_written_bytes,
                        }),
                    )
                })
                .collect())
        }
    }
