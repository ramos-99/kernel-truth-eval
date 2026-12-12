import subprocess, sys, os
wt = sys.argv[1]; out = sys.argv[2]
W='src/udev/udev-watch-fanotify.c'; U='src/basic/fanotify-util.c'
V = {
 'classic-group': [(W, 'FAN_CLASS_NOTIF | FAN_CLOEXEC | FAN_NONBLOCK | FAN_REPORT_FID,', 'FAN_CLASS_NOTIF | FAN_CLOEXEC | FAN_NONBLOCK,')],
 'no-fsid-check': [(W, '                if (memeqzero(&manager->dev_statfs.f_fsid, sizeof(manager->dev_statfs.f_fsid)))\n', '                if (false)\n')],
 'mark-opath-dirfd': [(U, 'fanotify_mark(fanotify_fd, flags, mask, AT_FDCWD, FORMAT_PROC_FD_PATH(fd))', 'fanotify_mark(fanotify_fd, flags, mask, fd, NULL)')],
 'mark-open-rw': [(W, '''        _cleanup_close_ int fd = sd_device_open(dev, O_CLOEXEC | O_NOFOLLOW | O_PATH);
        if (fd < 0)
                return fd;
''', '''        const char *devnode;
        int r = sd_device_get_devname(dev, &devnode);
        if (r == -ENOENT)
                return -ENOEXEC;
        if (r < 0)
                return r;
        _cleanup_close_ int fd = RET_NERRNO(open(devnode, O_CLOEXEC | O_NOFOLLOW | O_RDWR | O_NONBLOCK));
        if (fd < 0)
                return fd;
'''),
                  (U, 'fanotify_mark(fanotify_fd, flags, mask, AT_FDCWD, FORMAT_PROC_FD_PATH(fd))', 'fanotify_mark(fanotify_fd, flags, mask, fd, NULL)')],
 'handle-rdonly': [(U, 'open_by_handle_at(mount_fd, fh, O_CLOEXEC | O_PATH)', 'open_by_handle_at(mount_fd, fh, O_CLOEXEC | O_RDONLY | O_NONBLOCK)')],
 'mount-fd-opath': [(W, 'open("/dev/", O_CLOEXEC | O_DIRECTORY)', 'open("/dev/", O_CLOEXEC | O_DIRECTORY | O_PATH)')],
 'env-ignored': [(W, 'r = secure_getenv_bool("SYSTEMD_UDEV_USE_INOTIFY");', 'r = secure_getenv_bool("SYSTEMD_UDEV_USE_INOTIFY_UNUSED") * 0;')],
 'end-noop': [(W, '        r = device_watch(worker->fanotify_fd, dev, /* add= */ false);\n', '        r = 0; /* the kernel drops marks of removed nodes */\n')],
 'devnode-path': [(W, '''        _cleanup_close_ int fd = sd_device_open(dev, O_CLOEXEC | O_NOFOLLOW | O_PATH);
        if (fd < 0)
                return fd;

        return fanotify_mark_fd(
                        fanotify_fd,
                        (add ? FAN_MARK_ADD : FAN_MARK_REMOVE) | FAN_MARK_INODE,
                        FAN_CLOSE_WRITE,
                        fd);''', '''        const char *devnode;
        int r = sd_device_get_devname(dev, &devnode);
        if (r == -ENOENT)
                return -ENOEXEC;
        if (r < 0)
                return r;

        return RET_NERRNO(fanotify_mark(
                        fanotify_fd,
                        (add ? FAN_MARK_ADD : FAN_MARK_REMOVE) | FAN_MARK_INODE | FAN_MARK_DONT_FOLLOW,
                        FAN_CLOSE_WRITE,
                        AT_FDCWD, devnode));''')],
}
for name, edits in V.items():
    subprocess.run(['git','-C',wt,'checkout','-q','--','.'], check=True)
    for f, a, b in edits:
        p = os.path.join(wt, f); s = open(p).read()
        assert s.count(a) == 1, (name, f, a)
        open(p,'w').write(s.replace(a, b))
    d = subprocess.run(['git','-C',wt,'diff'], check=True, capture_output=True, text=True).stdout
    open(os.path.join(out, name + '.patch'), 'w').write(d)
subprocess.run(['git','-C',wt,'checkout','-q','--','.'], check=True)
