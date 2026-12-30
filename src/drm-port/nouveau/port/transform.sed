# SPDX-License-Identifier: MIT
# transform.sed -- the mechanical part of porting Linux nouveau onto OpenBSD's drm layer.
#
# OpenBSD's linux compat maps Linux's struct mutex onto its sleeping rwlock and
# Linux's spinlock_t onto its spinning struct mutex (include/linux/mutex.h,
# spinlock_types.h), so a Linux driver cannot keep the Linux names: OpenBSD edits
# each driver it ports (i915: mutex_init -> rw_init, spin_lock_init -> mtx_init,
# msleep -> drm_msleep, struct mutex -> struct rwlock).  This script makes the
# same edits to a copy of linux/ at build time, so linux/ stays verbatim upstream.
#
# The init calls are renamed, not rewritten: nouveau_prelude.h supplies the
# bodies.  A plain mutex_init macro is impossible because obsd_kern.h's mtx_init
# expands to illumos' four-argument mutex_init().
s/\<struct mutex\>/struct rwlock/g
s/\<mutex_init(/nouveau_mutex_init(/g
s/\<spin_lock_init(/nouveau_spin_lock_init(/g
s/\<rwlock_init(/nouveau_spin_lock_init(/g
s/\<msleep(/drm_msleep(/g
# sys/queue.h owns LIST_HEAD(name, type); OpenBSD's linux compat spells the Linux one DRM_LIST_HEAD.
s/\<LIST_HEAD(\([A-Za-z0-9_]*\));/DRM_LIST_HEAD(\1);/g
# OpenBSD's struct i2c_algo_bit_data wraps its own bit-bang controller; nouveau fills in Linux's
# fields.  nouveau gets its own type (nouveau_prelude.h) and always takes its internal bit-bang path.
s/\<i2c_algo_bit_data\>/nouveau_i2c_algo_bit_data/g
s/\<i2c_bit_add_bus(/nouveau_i2c_bit_add_bus(/g
# Linux's struct page is OpenBSD's struct vm_page (OpenBSD's i915 and amdgpu make the same edit).
s/\<struct page\>/struct vm_page/g
# The calling process: Linux's task_struct fields are OpenBSD's struct process fields.
s/\<current->comm\>/curproc->p_p->ps_comm/g
s/\<current->pid\>/curproc->p_p->ps_pid/g
s/\<task_pid_nr(current)/curproc->p_p->ps_pid/g
# Platform-supplied ROM images (Linux's pdev->rom, from EFI) don't exist on illumos: shadowpci's
# "platform" source always finds none and nouveau tries the next VBIOS source.
s/\<pdev->romlen\>/0/g
s/\<pdev->rom\>/0/g
# OpenBSD's struct i2c_adapter has no owner and no struct device (it is not a sysfs node).
/\<i2c\.owner = THIS_MODULE;/d
/\<i2c\.dev\.parent = device->dev;/d
# TTM's address space for user mappings: OpenBSD's ttm_device_init() ignores it (its amdgpu passes NULL).
s/\<dev->anon_inode->i_mapping\>/NULL/g
# Linux's pci_dev embeds its struct device; OpenBSD's points at the attached drm parent (pdev->_dev, set by
# drm_attach_pci), whose dv_private is the GPU's dip on illumos.  Platform (Tegra) devices keep &pdev->dev.
s/&pci_dev->dev\>/pci_dev->_dev/g
s/ACPI_HANDLE(&pdev->dev)/ACPI_HANDLE(pdev->_dev)/g
s/nouveau_pmops_\(resume\|suspend\)(&pdev->dev)/nouveau_pmops_\1(pdev->_dev)/g
s/(&driver_pci, &pdev->dev,/(\&driver_pci, pdev->_dev,/g
# The upstream link's top speed: Linux caches it in pci_bus; OpenBSD reads the bridge's link capability.
s/\<pci->pdev->bus->max_bus_speed\>/nouveau_bus_max_speed(pci->pdev->bus)/g
# The backlight's connector: Linux finds it through the sysfs parent; OpenBSD's backlight_device has no
# struct device, so it comes from the encoder nouveau registered as the backlight's data.
s/dev_get_drvdata(bd->dev\.parent)/nouveau_bl_connector(bd)/g
# ACPICA buffers (ACPI_ALLOCATE_BUFFER) are AcpiOsAllocate'd on illumos, not kmalloc'd as on Linux:
# free them with ACPI_FREE (the r535 _DOD buffer and the VBIOS _ROM chunk).  mxm's WMI path is not
# reachable (no WMI on illumos: wmi_evaluate_method fails first).
s/\<kfree(output\.pointer);/ACPI_FREE(output.pointer);/
s/\<kfree(buffer\.pointer);/ACPI_FREE(buffer.pointer);/
# Linux's PAGE_MASK is ~(PAGE_SIZE - 1), the page-aligned part; OpenBSD's (obsd_vm.h) is PAGE_SIZE - 1, the
# offset in the page.  Every nouveau use is Linux's (VM_BIND's alignment checks, nvkm's vmm, devinit fbmem),
# so they take nouveau_prelude.h's LINUX_PAGE_MASK.
s/\<PAGE_MASK\>/LINUX_PAGE_MASK/g
# Linux 7.0's ttm_device_init() takes allocation flags, OpenBSD's drm core two booleans (nouveau_prelude.h).
s/\<ttm_device_init(/nouveau_ttm_device_init(/g
