//go:build illumos

package vul

import (
	"context"
	"errors"
	"log/slog"
	"sync"

	"github.com/derailed/k9s/internal/config"
	"github.com/derailed/k9s/internal/slogs"
)

// ImgScanner is the image scanner; on illumos it never initializes, so k9s shows no vulnerability column.
var ImgScanner *imageScanner

type imageScanner struct {
	scans  Scans
	mx     sync.RWMutex
	config config.ImageScans
	log    *slog.Logger
}

// NewImageScanner returns a scanner that reports why image scans are off on illumos.
func NewImageScanner(cfg config.ImageScans, l *slog.Logger) *imageScanner {
	return &imageScanner{scans: make(Scans), config: cfg, log: l.With(slogs.Subsys, "vul")}
}

func (s *imageScanner) ShouldExcludes(ns string, lbls map[string]string) bool {
	return s.config.ShouldExclude(ns, lbls)
}

// GetScan fetch scan for a given image. Returns ok=false when not found.
func (s *imageScanner) GetScan(img string) (*Scan, bool) {
	s.mx.RLock()
	defer s.mx.RUnlock()
	scan, ok := s.scans[img]
	return scan, ok
}

// Init logs that the vulnerability database is not available (grype and syft do not build for illumos).
func (s *imageScanner) Init(string, string) {
	s.log.Error("VulDb load failed", slogs.Error, errors.New("image scans need grype, which this illumos build leaves out"))
}

func (*imageScanner) Stop()                              {}
func (*imageScanner) Score(...string) string             { return scorer(0).String() }
func (*imageScanner) IsInitialized() bool                { return false }
func (*imageScanner) Enqueue(context.Context, ...string) {}
