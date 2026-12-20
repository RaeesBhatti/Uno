import "file:./ambient.uno" as ambient

export law fortyTwo():
  ambient.twinB(x: ambient.makeTwin()) == 42
