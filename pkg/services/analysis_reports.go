package services

import (
	"encoding/json"
	"strconv"
	"time"

	"github.com/mayswind/ezbookkeeping/pkg/core"
	"github.com/mayswind/ezbookkeeping/pkg/datastore"
	"github.com/mayswind/ezbookkeeping/pkg/errs"
	"github.com/mayswind/ezbookkeeping/pkg/log"
	"github.com/mayswind/ezbookkeeping/pkg/models"
	"github.com/mayswind/ezbookkeeping/pkg/settings"
	"github.com/mayswind/ezbookkeeping/pkg/uuid"
)

// AnalysisReportService represents AI analysis report service
type AnalysisReportService struct {
	ServiceUsingDB
	ServiceUsingConfig
	ServiceUsingUuid
}

// Initialize an analysis report service singleton instance
var (
	AnalysisReports = &AnalysisReportService{
		ServiceUsingDB: ServiceUsingDB{
			container: datastore.Container,
		},
		ServiceUsingConfig: ServiceUsingConfig{
			container: settings.Container,
		},
		ServiceUsingUuid: ServiceUsingUuid{
			container: uuid.Container,
		},
	}
)

// GetLatestByUidAndYear returns the stored analysis report of the user and year, or nil if not exists.
func (s *AnalysisReportService) GetLatestByUidAndYear(c core.Context, uid int64, year int32) (*models.AnalysisReport, error) {
	if uid <= 0 {
		return nil, errs.ErrUserIdInvalid
	}
	report := &models.AnalysisReport{}
	has, err := s.UserDataDB(uid).NewSession(c).Where("uid=? AND year=?", uid, year).Desc("updated_unix_time").Get(report)
	if err != nil {
		return nil, err
	}
	if !has {
		return nil, nil
	}
	return report, nil
}

// SaveReport inserts or updates the analysis report of the user and year.
func (s *AnalysisReportService) SaveReport(c core.Context, uid int64, year int32, reportDate int32, summary string, highlights []string, tips []string, model string) error {
	if uid <= 0 {
		return errs.ErrUserIdInvalid
	}
	highlightsJson, err := json.Marshal(highlights)
	if err != nil {
		return errs.ErrOperationFailed
	}
	tipsJson, err := json.Marshal(tips)
	if err != nil {
		return errs.ErrOperationFailed
	}
	now := time.Now().Unix()
	existing, err := s.GetLatestByUidAndYear(c, uid, year)
	if err != nil {
		return err
	}
	if existing != nil {
		updateModel := &models.AnalysisReport{
			ReportDate:      reportDate,
			Summary:         summary,
			HighlightsJson:  string(highlightsJson),
			TipsJson:        string(tipsJson),
			Model:           model,
			UpdatedUnixTime: now,
		}
		_, err = s.UserDataDB(uid).NewSession(c).Cols("report_date", "summary", "highlights_json", "tips_json", "model", "updated_unix_time").
			Where("report_id=?", existing.ReportId).Update(updateModel)
		return err
	}
	reportId := s.GenerateUuid(uuid.UUID_TYPE_ANALYSIS_REPORT)
	if reportId <= 0 {
		return errs.ErrOperationFailed
	}
	report := &models.AnalysisReport{
		ReportId:        reportId,
		Uid:             uid,
		Year:            year,
		ReportDate:      reportDate,
		Summary:         summary,
		HighlightsJson:  string(highlightsJson),
		TipsJson:        string(tipsJson),
		Model:           model,
		CreatedUnixTime: now,
		UpdatedUnixTime: now,
	}
	_, err = s.UserDataDB(uid).NewSession(c).Insert(report)
	return err
}

// GetActiveUserIds returns distinct user ids who have income/expense transactions within the given transaction time range.
func (s *AnalysisReportService) GetActiveUserIds(c core.Context, minTransactionTime int64, maxTransactionTime int64) ([]int64, error) {
	sql := "SELECT DISTINCT uid FROM `transaction` WHERE deleted=0 AND type IN (2,3) AND transaction_time>=? AND transaction_time<=?"
	sess := s.UserDataDB(0).NewSession(c)
	defer sess.Close()
	rows, err := sess.QueryString(sql, minTransactionTime, maxTransactionTime)
	if err != nil {
		return nil, err
	}
	ids := make([]int64, 0, len(rows))
	for _, row := range rows {
		uidStr := row["uid"]
		uid, parseErr := strconv.ParseInt(uidStr, 10, 64)
		if parseErr != nil || uid <= 0 {
			log.Warnf(c, "[analysis_reports.GetActiveUserIds] invalid uid value \"%s\"", uidStr)
			continue
		}
		ids = append(ids, uid)
	}
	return ids, nil
}
