package main

import (
	"golang.org/x/sys/windows"
	"unsafe"
)

// The worker reads no program until the parent successfully attaches this job.
func restrict(pid int) (func(), error) {
	job, e := windows.CreateJobObject(nil, nil)
	if e != nil {
		return nil, e
	}
	closeJob := func() { windows.CloseHandle(job) }
	var info windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	lim := &info.BasicLimitInformation
	lim.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | windows.JOB_OBJECT_LIMIT_PROCESS_MEMORY | windows.JOB_OBJECT_LIMIT_ACTIVE_PROCESS | windows.JOB_OBJECT_LIMIT_PROCESS_TIME
	lim.ActiveProcessLimit = 1
	lim.PerProcessUserTimeLimit = 3 * 10000000
	info.ProcessMemoryLimit = 192 << 20
	_, e = windows.SetInformationJobObject(job, windows.JobObjectExtendedLimitInformation, uintptr(unsafe.Pointer(&info)), uint32(unsafe.Sizeof(info)))
	if e != nil {
		closeJob()
		return nil, e
	}
	proc, e := windows.OpenProcess(windows.PROCESS_SET_QUOTA|windows.PROCESS_TERMINATE, false, uint32(pid))
	if e != nil {
		closeJob()
		return nil, e
	}
	defer windows.CloseHandle(proc)
	if e = windows.AssignProcessToJobObject(job, proc); e != nil {
		closeJob()
		return nil, e
	}
	return closeJob, nil
}
