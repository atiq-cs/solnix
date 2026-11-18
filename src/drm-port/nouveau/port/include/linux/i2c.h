/* SPDX-License-Identifier: MIT */
/*
 * <linux/i2c.h> for nouveau on illumos: OpenBSD's header, plus the Linux i2c
 * client-device types nouveau's i2c, therm and dispnv04 code names.  On the
 * X1E's GA103 nothing creates an i2c client (GSP-RM owns the sensors), so these
 * only have to compile; the functions are in the unresolved list until a chip
 * that needs them is in scope.
 */
#ifndef _NVK1_LINUX_I2C_H
#define _NVK1_LINUX_I2C_H
#include_next <linux/i2c.h>

struct i2c_device_id {
	char		name[I2C_NAME_SIZE];
	unsigned long	driver_data;
};
struct i2c_board_info {
	char		type[I2C_NAME_SIZE];
	unsigned short	flags;
	unsigned short	addr;
	void		*platform_data;
};
#define I2C_BOARD_INFO(dev_type, dev_addr)	.type = dev_type, .addr = (dev_addr)
/*
 * Linux's client embeds a full struct device; OpenBSD's struct device is a
 * different object, so the client carries only what nouveau reads from it:
 * dev.driver, and the driver's owner.
 */
struct i2c_client_driver {
	struct module	*owner;
	const char	*name;
};
struct i2c_client {
	unsigned short	flags;
	unsigned short	addr;
	char		name[I2C_NAME_SIZE];
	struct i2c_adapter *adapter;
	struct {
		struct i2c_client_driver *driver;
	} dev;
};
struct i2c_driver {
	int	(*probe)(struct i2c_client *);
	void	(*remove)(struct i2c_client *);
	int	(*detect)(struct i2c_client *, struct i2c_board_info *);
	const struct i2c_device_id *id_table;
	struct i2c_client_driver driver;
};
#define to_i2c_driver(d)	container_of((d), struct i2c_driver, driver)
extern struct i2c_client *i2c_new_client_device(struct i2c_adapter *, const struct i2c_board_info *);
extern void i2c_unregister_device(struct i2c_client *);
extern bool i2c_client_has_driver(struct i2c_client *);
extern int i2c_master_send(const struct i2c_client *, const char *, int);
extern int i2c_master_recv(const struct i2c_client *, char *, int);
extern int i2c_add_driver(struct i2c_driver *);
extern void i2c_del_driver(struct i2c_driver *);
#endif
