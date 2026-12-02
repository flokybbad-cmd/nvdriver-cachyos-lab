#define GL_GLEXT_PROTOTYPES
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/gl.h>
#include <GL/glext.h>
#include <fcntl.h>
#include <gbm.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "%s failed (EGL %#x)\n", #expr, eglGetError()); return 1; } } while (0)

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    int fd = open(argv[1], O_RDWR | O_CLOEXEC);
    if (fd < 0) { perror(argv[1]); return 1; }
    struct gbm_device *gbm = gbm_create_device(fd);
    CHECK(gbm);
    EGLDisplay d = eglGetPlatformDisplay(EGL_PLATFORM_GBM_KHR, gbm, NULL);
    CHECK(d != EGL_NO_DISPLAY && eglInitialize(d, NULL, NULL));
    CHECK(eglBindAPI(EGL_OPENGL_API));
    EGLConfig config;
    EGLint count;
    EGLint attrs[] = { EGL_SURFACE_TYPE, 0, EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_NONE };
    CHECK(eglChooseConfig(d, attrs, &config, 1, &count) && count);
    EGLContext ctx = eglCreateContext(d, config, EGL_NO_CONTEXT, NULL);
    CHECK(ctx != EGL_NO_CONTEXT && eglMakeCurrent(d, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx));
    const char *renderer = (const char *)glGetString(GL_RENDERER);
    printf("GBM=%s EGL=%s GL_RENDERER=%s\n", gbm_device_get_backend_name(gbm),
           eglQueryString(d, EGL_VENDOR), renderer ? renderer : "unknown");
    CHECK(renderer && strstr(renderer, "RTX 3070"));
    GLuint fb, color;
    glGenFramebuffers(1, &fb);
    glBindFramebuffer(GL_FRAMEBUFFER, fb);
    glGenRenderbuffers(1, &color);
    glBindRenderbuffer(GL_RENDERBUFFER, color);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 1, 1);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, color);
    CHECK(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    glClearColor(0, 1, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    unsigned char rgba[4] = {0};
    glReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    CHECK(glGetError() == GL_NO_ERROR && memcmp(rgba, (unsigned char[]){0,255,0,255}, 4) == 0);
    puts("OpenGL readback PASS");
    glDeleteFramebuffers(1, &fb);
    glDeleteRenderbuffers(1, &color);
    eglMakeCurrent(d, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(d, ctx);
    eglTerminate(d);
    gbm_device_destroy(gbm);
    close(fd);
    return 0;
}
