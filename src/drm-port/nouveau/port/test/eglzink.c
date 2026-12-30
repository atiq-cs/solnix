/* SPDX-License-Identifier: MIT */
/*
 * eglzink.c -- headless EGL + GLES2 through Mesa's surfaceless platform:
 * print GL_RENDERER / GL_VERSION, clear a 64x64 FBO to a known colour and
 * read it back.  Run with GALLIUM_DRIVER=zink to put GL on a Vulkan driver.
 * "eglzink: PASS" when the pixel matches.
 */
#include <stdio.h>
#include <string.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>

int
main(void)
{
	PFNEGLGETPLATFORMDISPLAYEXTPROC gpd = (PFNEGLGETPLATFORMDISPLAYEXTPROC)
	    eglGetProcAddress("eglGetPlatformDisplayEXT");
	EGLDisplay d;
	EGLint maj, min, n;
	EGLConfig cfg;
	EGLContext ctx;
	const EGLint ca[] = { EGL_SURFACE_TYPE, 0, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
	    EGL_NONE };
	const EGLint xa[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
	GLuint fb, rb;
	unsigned char px[4] = { 0 };

	if (gpd == NULL)
		return (printf("eglzink: no eglGetPlatformDisplayEXT\n"), 1);
	d = gpd(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
	if (!eglInitialize(d, &maj, &min))
		return (printf("eglzink: eglInitialize 0x%x\n", eglGetError()), 1);
	printf("EGL %d.%d %s\n", maj, min, eglQueryString(d, EGL_VENDOR));
	if (!eglChooseConfig(d, ca, &cfg, 1, &n) || n < 1)
		return (printf("eglzink: no config\n"), 1);
	eglBindAPI(EGL_OPENGL_ES_API);
	ctx = eglCreateContext(d, cfg, EGL_NO_CONTEXT, xa);
	if (ctx == EGL_NO_CONTEXT ||
	    !eglMakeCurrent(d, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx))
		return (printf("eglzink: context 0x%x\n", eglGetError()), 1);
	printf("GL_RENDERER: %s\nGL_VERSION: %s\n",
	    (const char *)glGetString(GL_RENDERER),
	    (const char *)glGetString(GL_VERSION));

	/* One clear into a renderbuffer, read back. */
	glGenFramebuffers(1, &fb);
	glGenRenderbuffers(1, &rb);
	glBindRenderbuffer(GL_RENDERBUFFER, rb);
	glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA4, 64, 64);
	glBindFramebuffer(GL_FRAMEBUFFER, fb);
	glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
	    GL_RENDERBUFFER, rb);
	glClearColor(1.0f, 0.0f, 1.0f, 1.0f);
	glClear(GL_COLOR_BUFFER_BIT);
	glReadPixels(7, 9, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
	printf("pixel %u %u %u %u\n", px[0], px[1], px[2], px[3]);
	eglTerminate(d);
	if (px[0] == 255 && px[1] == 0 && px[2] == 255 && px[3] == 255) {
		printf("eglzink: PASS\n");
		return (0);
	}
	printf("eglzink: FAIL\n");
	return (1);
}
