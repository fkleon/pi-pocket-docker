module example.com/pi-pocket-smolvm

go 1.25.0

require github.com/smol-machines/smol/sdk/go v1.39.2

require github.com/ebitengine/purego v0.11.3 // indirect

// DiskVolumes is not in the published SDK yet. This local replace uses the
// feature branch checkout at /workspace/smol.
replace github.com/smol-machines/smol/sdk/go => ../../../smolvm/smol/sdk/go
