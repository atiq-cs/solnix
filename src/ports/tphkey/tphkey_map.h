/*
 * tphkey_map.h -- the ThinkPad HKEY event -> evdev key map (tphkey_map.c).
 */
#ifndef	_TPHKEY_MAP_H
#define	_TPHKEY_MAP_H

typedef struct tphkey_map {
	int	ev;		/* HKEY event code (MHKP) */
	int	key;		/* evdev KEY_* code */
} tphkey_map_t;

int tphkey_key(int);
const tphkey_map_t *tphkey_map_entry(unsigned);
unsigned tphkey_mask(void);

#endif	/* _TPHKEY_MAP_H */
