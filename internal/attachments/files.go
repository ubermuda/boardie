package attachments

import (
	"context"
	"fmt"
	"os"
	"strings"

	"gocloud.dev/blob"
	"gocloud.dev/blob/fileblob"
	_ "gocloud.dev/blob/s3blob" // for s3:// addresses
)

// OpenFiles opens the place where files go: a folder, or s3://bucket with its
// settings.
func OpenFiles(ctx context.Context, where string) (*blob.Bucket, error) {
	if strings.HasPrefix(where, "s3://") {
		b, err := blob.OpenBucket(ctx, where)
		if err != nil {
			return nil, fmt.Errorf("opening the S3 bucket: %w", err)
		}
		return b, nil
	}
	b, err := fileblob.OpenBucket(where, &fileblob.Options{CreateDir: true, DirFileMode: 0o700, NoTempDir: true, Metadata: fileblob.MetadataDontWrite})
	if err != nil {
		return nil, fmt.Errorf("opening the folder for attachments: %w", err)
	}
	// Better to find out now than at the first upload.
	f, err := os.CreateTemp(where, ".check-*")
	if err != nil {
		b.Close()
		return nil, fmt.Errorf("the folder for attachments can’t be written to: %w", err)
	}
	f.Close()
	os.Remove(f.Name())
	return b, nil
}
