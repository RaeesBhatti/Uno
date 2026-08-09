type FileStatus=FileStatus(regular:Bool,size:Int)
extern "./host.h" for posix { function "inspect" as inspectFile(descriptor:Int):Result<FileStatus,Int> where { return:"int" output:pod("struct stat",maximumBytes:512){regular:"st_mode" using "S_ISREG" size:"st_size"} failure:nonzero(errno) } }
