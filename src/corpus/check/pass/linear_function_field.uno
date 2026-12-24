// Function values are unrestricted even when their signature consumes a resource.
type =File = File(fd: Int)
type Consumer = Consumer(run: (file: =File) => Int)

function main(consumer: Consumer): Int {
  return consumer.run(file: File(fd: 0))
}
