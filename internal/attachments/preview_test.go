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
	"io"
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
	small := shrink(bytes.NewReader(b.Bytes()), pictures["image/gif"], nil)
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
	if s := size(t, shrink(bytes.NewReader(turned), pictures["image/jpeg"], nil)); s != image.Pt(320, 480) {
		t.Fatal(s)
	}
}

// What is kept while an image is opened depends on how it is stored, and not only
// on its size.
func TestImagesThatNeedTooMuchMemory(t *testing.T) {
	encode := func(img image.Image) []byte {
		var b bytes.Buffer
		if err := png.Encode(&b, img); err != nil {
			t.Fatal(err)
		}
		return b.Bytes()
	}
	photo := func(w, h int) []byte {
		var b bytes.Buffer
		if err := jpeg.Encode(&b, image.NewYCbCr(image.Rect(0, 0, w, h), image.YCbCrSubsampleRatio420), nil); err != nil {
			t.Fatal(err)
		}
		return b.Bytes()
	}
	// The same photo, but it says that it is progressive. Only the header is read.
	progressive := bytes.Replace(photo(6000, 4000), []byte{0xff, 0xc0}, []byte{0xff, 0xc2}, 1)
	for _, c := range []struct {
		name, kind string
		file       []byte
		preview    bool
	}{
		{"a photo of 24 megapixels", "image/jpeg", photo(6000, 4000), true},
		{"a progressive one", "image/jpeg", progressive, false},
		{"a screenshot of 24 megapixels", "image/png", encode(image.NewNRGBA(image.Rect(0, 0, 6000, 4000))), false},
		{"one with few colors", "image/png", encode(image.NewPaletted(image.Rect(0, 0, 6000, 4000), color.Palette{color.Black})), true},
		{"a normal screenshot", "image/png", encode(image.NewNRGBA(image.Rect(0, 0, 3840, 2160))), true},
	} {
		var before, after runtime.MemStats
		runtime.ReadMemStats(&before)
		small := shrink(bytes.NewReader(c.file), pictures[c.kind], nil)
		runtime.ReadMemStats(&after)
		if (small != nil) != c.preview {
			t.Errorf("%s: preview %v", c.name, small != nil)
		}
		if mb := (after.TotalAlloc - before.TotalAlloc) >> 20; mb > 80 {
			t.Errorf("%s used %d MB", c.name, mb)
		}
	}
}

func TestLargeAndClearImages(t *testing.T) {
	var b bytes.Buffer
	png.Encode(&b, image.NewPaletted(image.Rect(0, 0, 6000, 5000), color.Palette{color.Black}))
	if shrink(bytes.NewReader(b.Bytes()), pictures["image/png"], nil) != nil {
		t.Fatal("an image of 30 megapixels got a preview")
	}
	b.Reset()
	png.Encode(&b, image.NewNRGBA(image.Rect(0, 0, 40, 30))) // see-through
	img, err := jpeg.Decode(bytes.NewReader(shrink(bytes.NewReader(b.Bytes()), pictures["image/png"], nil)))
	if err != nil {
		t.Fatal(err)
	}
	if r, _, _, _ := img.At(5, 5).RGBA(); r>>8 < 250 || img.Bounds().Dx() != 40 {
		t.Fatalf("%v %v", img.At(5, 5), img.Bounds())
	}
}

// Opening one takes whole rows on top of the image itself.
func TestVeryWideImages(t *testing.T) {
	for _, c := range []struct {
		w, h  int
		opens bool
	}{{7_800_000, 1, false}, {1, 7_800_000, false}, {mostSide + 1, 1, false}, {mostSide, 100, true}, {100, mostSide, true}} {
		var b bytes.Buffer
		if err := png.Encode(&b, image.NewNRGBA64(image.Rect(0, 0, c.w, c.h))); err != nil {
			t.Fatal(err)
		}
		file := bytes.NewReader(b.Bytes())
		var before, after runtime.MemStats
		runtime.ReadMemStats(&before)
		preview := shrink(file, pictures["image/png"], nil)
		s := &Service{turn: make(chan struct{}, 1)}
		file.Seek(0, io.SeekStart)
		face, err := s.Square(t.Context(), file)
		runtime.ReadMemStats(&after)
		if (preview != nil) != c.opens || (face != nil) != c.opens || (err == nil) != c.opens {
			t.Errorf("%d by %d: preview %v, face %v, %v", c.w, c.h, preview != nil, face != nil, err)
		}
		mb := (after.TotalAlloc - before.TotalAlloc) >> 20
		if mb > 130 || !c.opens && mb > 1 { // 50 MB for the image, and it is opened twice
			t.Errorf("%d by %d used %d MB", c.w, c.h, mb)
		}
	}
}
