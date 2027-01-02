package models

import "encoding/json"

// AnalysisReport represents the daily AI-generated analysis report of a user's yearly statistics
type AnalysisReport struct {
	ReportId        int64  `xorm:"PK"`
	Uid             int64  `xorm:"INDEX(IDX_analysis_report_uid_year) NOT NULL"`
	Year            int32  `xorm:"INDEX(IDX_analysis_report_uid_year) NOT NULL"`
	ReportDate      int32  `xorm:"NOT NULL"`
	Summary         string `xorm:"TEXT"`
	HighlightsJson  string `xorm:"TEXT"`
	TipsJson        string `xorm:"TEXT"`
	Model           string `xorm:"VARCHAR(100)"`
	CreatedUnixTime int64
	UpdatedUnixTime int64
}

// AnalysisReportResponse represents the view-object of an analysis report
type AnalysisReportResponse struct {
	ReportId    int64    `json:"reportId,string"`
	Year        int32    `json:"year"`
	ReportDate  string   `json:"reportDate"`
	Summary     string   `json:"summary"`
	Highlights  []string `json:"highlights"`
	Tips        []string `json:"tips"`
	Model       string   `json:"model,omitempty"`
	GeneratedAt int64    `json:"generatedAt"`
}

// AnalysisReportLatestResponse wraps the latest report (report is null if not generated yet)
type AnalysisReportLatestResponse struct {
	Report *AnalysisReportResponse `json:"report"`
}

// ToResponse converts database model to view-object
func (r *AnalysisReport) ToResponse() *AnalysisReportResponse {
	var highlights []string
	var tips []string
	_ = json.Unmarshal([]byte(r.HighlightsJson), &highlights)
	_ = json.Unmarshal([]byte(r.TipsJson), &tips)
	if highlights == nil {
		highlights = []string{}
	}
	if tips == nil {
		tips = []string{}
	}
	date := ""
	if r.ReportDate > 0 {
		date = formatReportDate(r.ReportDate)
	}
	return &AnalysisReportResponse{
		ReportId:    r.ReportId,
		Year:        r.Year,
		ReportDate:  date,
		Summary:     r.Summary,
		Highlights:  highlights,
		Tips:        tips,
		Model:       r.Model,
		GeneratedAt: r.UpdatedUnixTime,
	}
}

func formatReportDate(value int32) string {
	year := value / 10000
	month := (value % 10000) / 100
	day := value % 100
	return formatDate(year, month, day)
}

func formatDate(year int32, month int32, day int32) string {
	// YYYY-MM-DD
	buf := make([]byte, 0, 10)
	buf = appendInt(buf, int64(year), 4)
	buf = append(buf, '-')
	buf = appendInt(buf, int64(month), 2)
	buf = append(buf, '-')
	buf = appendInt(buf, int64(day), 2)
	return string(buf)
}

func appendInt(dst []byte, value int64, width int) []byte {
	if value < 0 {
		value = 0
	}
	digits := make([]byte, 0, 8)
	if value == 0 {
		digits = append(digits, '0')
	}
	for value > 0 {
		digits = append(digits, byte('0'+value%10))
		value /= 10
	}
	for len(digits) < width {
		digits = append(digits, '0')
	}
	for i := len(digits) - 1; i >= 0; i-- {
		dst = append(dst, digits[i])
	}
	return dst
}
