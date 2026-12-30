/* xdp-sealed-fd-illumos.c -- inserted into xdg-desktop-portal 1.20.4's src/xdp-sealed-fd.c on illumos by
 * xdg-desktop-portal-illumos.py, after its includes.
 *
 * Linux seals a memfd (F_SEAL_GROW, F_SEAL_WRITE, F_SEAL_SHRINK) so the app that sent an icon or a sound can't change it
 * after the portal validated it. illumos has neither memfd_create() nor file seals. Instead the portal copies what the
 * app sent into an anonymous POSIX shm object that only the portal holds (shm_open, then shm_unlink at once, mode 0600),
 * before validating anything: the app has no descriptor to the copy, so the validated bytes can't change, which is the
 * guarantee the seals give. The copy is capped at 16 MiB; the validators reject anything near that size anyway.
 */
#include <sys/mman.h>
#include <sys/stat.h>

/* A new anonymous shm object, open read-write; -1 with errno set on failure. */
static int
xdp_private_shm (void)
{
  char name[64];
  int fd;

  g_snprintf (name, sizeof name, "/xdp-sealed-fd-%ld-%u", (long) getpid (), g_random_int ());
  fd = shm_open (name, O_RDWR | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR);
  if (fd != -1)
    (void) shm_unlink (name);
  return fd;
}

/* Copy everything readable from fd into a new private shm object and return it (fd is left open); -1 with errno set on
 * failure, or EFBIG past the cap. */
static int
xdp_private_copy (int fd)
{
  char buf[65536];
  off_t total = 0;
  ssize_t n;
  int copy = xdp_private_shm ();

  if (copy == -1)
    return -1;
  if (lseek (fd, 0, SEEK_SET) == -1 && errno != ESPIPE)
    goto fail;
  while ((n = read (fd, buf, sizeof buf)) != 0)
    {
      ssize_t w = 0;

      if (n < 0)
        {
          if (errno == EINTR)
            continue;
          goto fail;
        }
      total += n;
      if (total > 16 * 1024 * 1024)
        {
          errno = EFBIG;
          goto fail;
        }
      while (w < n)
        {
          ssize_t r = write (copy, buf + w, n - w);

          if (r < 0)
            {
              if (errno == EINTR)
                continue;
              goto fail;
            }
          w += r;
        }
    }
  return copy;

fail:
  {
    int saved = errno;

    close (copy);
    errno = saved;
  }
  return -1;
}

#define memfd_create(name, flags) xdp_private_shm ()
