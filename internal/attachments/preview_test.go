package attachments

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/color/palette"
	"image/gif"
	"image/jpeg"
	"image/png"
	"runtime"
	"testing"
)

func size(t *testing.T, small []byte) image.Point {
	t.Helper()
	c, err := jpeg.DecodeConfig(bytes.NewReader(small))
	if err != nil {
		t.Fatal(err)
	}
	return image.Pt(c.Width, c.Height)
}

// A long animation used to be read completely, which took gigabytes.
func TestAnimationsUseLittleMemory(t *testing.T) {
	g := &gif.GIF{}
	for range 300 {
		g.Image, g.Delay = append(g.Image, image.NewPaletted(image.Rect(0, 0, 800, 600), palette.Plan9)), append(g.Delay, 4)
	}
	var b bytes.Buffer
	if err := gif.EncodeAll(&b, g); err != nil {
		t.Fatal(err)
	}
	g = nil
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	small := shrink(bytes.NewReader(b.Bytes()), pictures["image/gif"])
	runtime.ReadMemStats(&after)
	if s := size(t, small); s != image.Pt(480, 360) {
		t.Fatal(s)
	}
	if mb := (after.TotalAlloc - before.TotalAlloc) >> 20; mb > 20 {
		t.Fatalf("used %d MB", mb)
	}
}

func TestPhotosAreTurnedTheRightWayUp(t *testing.T) {
	var b bytes.Buffer
	if err := jpeg.Encode(&b, image.NewGray(image.Rect(0, 0, 900, 600)), nil); err != nil {
		t.Fatal(err)
	}
	// An Exif block that says: turn it by 90 degrees.
	exif := append([]byte("Exif\x00\x00MM\x00*\x00\x00\x00\x08\x00\x01"), 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, 6, 0, 0, 0, 0, 0, 0)
	head := binary.BigEndian.AppendUint16([]byte{0xff, 0xd8, 0xff, 0xe1}, uint16(len(exif)+2))
	turned := append(append(head, exif...), b.Bytes()[2:]...)
	if s := size(t, shrink(bytes.NewReader(turned), pictures["image/jpeg"])); s != image.Pt(320, 480) {
		t.Fatal(s)
	}
}

func TestLargeAndClearImages(t *testing.T) {
	var b bytes.Buffer
	png.Encode(&b, image.NewPaletted(image.Rect(0, 0, 6000, 5000), color.Palette{color.Black}))
	if shrink(bytes.NewReader(b.Bytes()), pictures["image/png"]) != nil {
		t.Fatal("an image of 30 megapixels got a preview")
	}
	b.Reset()
	png.Encode(&b, image.NewNRGBA(image.Rect(0, 0, 40, 30))) // see-through
	img, err := jpeg.Decode(bytes.NewReader(shrink(bytes.NewReader(b.Bytes()), pictures["image/png"])))
	if err != nil {
		t.Fatal(err)
	}
	if r, _, _, _ := img.At(5, 5).RGBA(); r>>8 < 250 || img.Bounds().Dx() != 40 {
		t.Fatalf("%v %v", img.At(5, 5), img.Bounds())
	}
}
