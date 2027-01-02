package api

import (
	"encoding/json"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/mayswind/ezbookkeeping/pkg/core"
	"github.com/mayswind/ezbookkeeping/pkg/errs"
	"github.com/mayswind/ezbookkeeping/pkg/llm"
	"github.com/mayswind/ezbookkeeping/pkg/llm/data"
	"github.com/mayswind/ezbookkeeping/pkg/log"
	"github.com/mayswind/ezbookkeeping/pkg/models"
	"github.com/mayswind/ezbookkeeping/pkg/services"
	"github.com/mayswind/ezbookkeeping/pkg/settings"
	"github.com/mayswind/ezbookkeeping/pkg/utils"
)

const (
	analysisReportDailyHour   = 4
	analysisReportDailyMinute = 30
	analysisReportInterval    = 5 * time.Minute
	analysisReportRetryDelay  = 30 * time.Minute
	analysisReportMaxAttempts = 2
)

const analysisReportSystemPrompt = `你是一个个人记账助手。根据给定的年度收支统计数据，用简洁、具体、可执行的中文做分析。
严格要求：
1. 只能使用提供的数据，禁止编造没有给出的数字或事件。
2. 只输出一个 JSON 对象，不要输出 markdown 代码块或任何额外解释。
3. JSON 格式：{"summary":"一句话总结，60字以内","highlights":["2到4条关键发现，每条40字以内"],"tips":["2到4条具体可执行建议，每条40字以内"]}。
4. 语气客观友好，不做投资建议。`

// AnalysisReportsApi represents AI analysis report api
type AnalysisReportsApi struct {
	ApiUsingConfig
}

// Initialize an analysis reports api singleton instance
var (
	AnalysisReports = &AnalysisReportsApi{
		ApiUsingConfig: ApiUsingConfig{
			container: settings.Container,
		},
	}
)

// GetLatestHandler returns the latest daily AI analysis report of current user
func (a *AnalysisReportsApi) GetLatestHandler(c *core.WebContext) (any, *errs.Error) {
	uid := c.GetCurrentUid()
	year := int32(time.Now().In(analysisLocation()).Year())

	if raw := c.Query("year"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed >= 2000 && parsed <= 2100 {
			year = int32(parsed)
		}
	}

	report, err := services.AnalysisReports.GetLatestByUidAndYear(c, uid, year)

	if err != nil {
		log.Errorf(c, "[analysis_reports.GetLatestHandler] failed to get report for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	resp := &models.AnalysisReportLatestResponse{}

	if report != nil {
		resp.Report = report.ToResponse()
	}

	return resp, nil
}

func analysisLocation() *time.Location {
	if loc, err := time.LoadLocation("Asia/Shanghai"); err == nil {
		return loc
	}

	return time.FixedZone("CST", 8*3600)
}

var analysisReportWorkerOnce sync.Once

// StartAnalysisReportWorker starts the daily background worker which generates the AI analysis report.
func StartAnalysisReportWorker() {
	analysisReportWorkerOnce.Do(func() {
		go runAnalysisReportWorker()
	})
}

func runAnalysisReportWorker() {
	c := core.NewNullContext()
	log.Infof(c, "[analysis_report_worker] worker started")

	lastAttempt := make(map[int64]time.Time)

	for {
		runAnalysisReportCycle(c, lastAttempt)
		time.Sleep(analysisReportInterval)
	}
}

func runAnalysisReportCycle(c core.Context, lastAttempt map[int64]time.Time) {
	config := settings.Container.GetCurrentConfig()

	if config == nil || config.AIRecognitionTaskLLMConfig == nil || config.AIRecognitionTaskLLMConfig.LLMProvider == "" {
		return
	}

	loc := analysisLocation()
	now := time.Now().In(loc)

	if now.Hour() < analysisReportDailyHour || (now.Hour() == analysisReportDailyHour && now.Minute() < analysisReportDailyMinute) {
		return
	}

	year := int32(now.Year())
	todayKey := int32(now.Year()*10000 + int(now.Month())*100 + now.Day())
	startTransactionTime, _, err := utils.GetTransactionTimeRangeByYearMonth(year, 1)

	if err != nil {
		log.Errorf(c, "[analysis_report_worker] failed to get year start transaction time, because %s", err.Error())
		return
	}

	_, endTransactionTime, err := utils.GetTransactionTimeRangeByYearMonth(year, 12)

	if err != nil {
		log.Errorf(c, "[analysis_report_worker] failed to get year end transaction time, because %s", err.Error())
		return
	}

	userIds, err := services.AnalysisReports.GetActiveUserIds(c, startTransactionTime, endTransactionTime)

	if err != nil {
		log.Errorf(c, "[analysis_report_worker] failed to list active users, because %s", err.Error())
		return
	}

	for _, uid := range userIds {
		if last, ok := lastAttempt[uid]; ok && now.Sub(last) < analysisReportRetryDelay {
			continue
		}

		existing, getErr := services.AnalysisReports.GetLatestByUidAndYear(c, uid, year)

		if getErr != nil {
			log.Errorf(c, "[analysis_report_worker] failed to get current report for user \"uid:%d\", because %s", uid, getErr.Error())
			continue
		}

		if existing != nil && existing.ReportDate == todayKey {
			continue
		}

		lastAttempt[uid] = now
		log.Infof(c, "[analysis_report_worker] generating %d analysis report for user \"uid:%d\"", year, uid)

		if genErr := generateAnalysisReport(c, config, uid, now); genErr != nil {
			log.Errorf(c, "[analysis_report_worker] failed to generate report for user \"uid:%d\", because %s", uid, genErr.Error())
		} else {
			delete(lastAttempt, uid)
		}
	}
}

type analysisCategoryStat struct {
	CategoryId int64
	Name       string
	Amount     int64
}

func generateAnalysisReport(c core.Context, config *settings.Config, uid int64, now time.Time) error {
	year := int32(now.Year())
	loc := analysisLocation()
	reportDate := int32(now.Year()*10000 + int(now.Month())*100 + now.Day())

	// noTags 必须为 false：true 的语义是「排除所有带标签的交易」，会把正常账单全部过滤掉
	monthlyAmounts, err := services.Transactions.GetAccountsAndCategoriesMonthlyInflowAndOutflow(c, uid, year, 1, year, 12, nil, false, "", loc, true)

	if err != nil {
		return err
	}

	var incomeByMonth [12]int64
	var expenseByMonth [12]int64
	categoryAmounts := make(map[int64]int64)

	for yearMonth, transactions := range monthlyAmounts {
		month := int(yearMonth % 100)

		if month < 1 || month > 12 {
			continue
		}

		for _, transaction := range transactions {
			amount := transaction.Amount

			if amount < 0 {
				amount = -amount
			}

			switch transaction.Type {
			case models.TRANSACTION_DB_TYPE_INCOME:
				incomeByMonth[month-1] += amount
			case models.TRANSACTION_DB_TYPE_EXPENSE:
				expenseByMonth[month-1] += amount
				categoryAmounts[transaction.CategoryId] += amount
			}
		}
	}

	var totalIncome, totalExpense int64

	for i := 0; i < 12; i++ {
		totalIncome += incomeByMonth[i]
		totalExpense += expenseByMonth[i]
	}

	if totalIncome <= 0 && totalExpense <= 0 {
		log.Warnf(c, "[analysis_report_worker] no income/expense data for user \"uid:%d\" in %d, skip generating", uid, year)
		return nil
	}

	log.Infof(c, "[analysis_report_worker] stats ready for user \"uid:%d\" in %d: income=%d expense=%d", uid, year, totalIncome, totalExpense)

	categories, _ := services.TransactionCategories.GetAllCategoriesByUid(c, uid, 0, -1)
	categoryNames := make(map[int64]string)

	for _, category := range categories {
		categoryNames[category.CategoryId] = category.Name
	}

	categoryStats := make([]analysisCategoryStat, 0, len(categoryAmounts))
	var otherAmount int64

	for categoryId, amount := range categoryAmounts {
		name, exists := categoryNames[categoryId]

		if !exists || name == "" {
			name = "未分类"
		}

		categoryStats = append(categoryStats, analysisCategoryStat{
			CategoryId: categoryId,
			Name:       name,
			Amount:     amount,
		})
	}

	sort.Slice(categoryStats, func(i, j int) bool {
		return categoryStats[i].Amount > categoryStats[j].Amount
	})

	topCount := 6

	if len(categoryStats) < topCount {
		topCount = len(categoryStats)
	}

	for i := topCount; i < len(categoryStats); i++ {
		otherAmount += categoryStats[i].Amount
	}

	topStats := categoryStats[:topCount]

	userPrompt := buildAnalysisUserPrompt(year, now, totalIncome, totalExpense, incomeByMonth, expenseByMonth, topStats, otherAmount)

	llmRequest := &data.LargeLanguageModelRequest{
		Stream:         false,
		SystemPrompt:   analysisReportSystemPrompt,
		UserPrompt:     []byte(userPrompt),
		UserPromptType: data.LARGE_LANGUAGE_MODEL_REQUEST_PROMPT_TYPE_TEXT,
	}

	var summary string
	var highlights []string
	var tips []string
	var lastErr error

	log.Infof(c, "[analysis_report_worker] prompting model for user \"uid:%d\" (%d chars)", uid, len(userPrompt))

	for attempt := 0; attempt < analysisReportMaxAttempts; attempt++ {
		llmResponse, callErr := llm.Container.GetJsonResponseByAIRecognitionTaskModel(c, uid, config, llmRequest)

		if callErr != nil {
			lastErr = callErr
			log.Warnf(c, "[analysis_report_worker] attempt %d failed for user \"uid:%d\", because %s", attempt+1, uid, callErr.Error())
			continue
		}

		if llmResponse == nil || strings.TrimSpace(llmResponse.Content) == "" {
			lastErr = fmt.Errorf("empty response")
			continue
		}

		var parseErr error
		summary, highlights, tips, parseErr = parseAnalysisReportContent(llmResponse.Content)

		if parseErr != nil {
			lastErr = parseErr
			log.Warnf(c, "[analysis_report_worker] attempt %d invalid content for user \"uid:%d\", because %s", attempt+1, uid, parseErr.Error())
			continue
		}

		lastErr = nil
		break
	}

	if lastErr != nil {
		return lastErr
	}

	if err := services.AnalysisReports.SaveReport(c, uid, year, reportDate, summary, highlights, tips, analysisReportModelName(config)); err != nil {
		return err
	}

	log.Infof(c, "[analysis_report_worker] generated %d analysis report for user \"uid:%d\"", year, uid)
	return nil
}

func buildAnalysisUserPrompt(year int32, now time.Time, totalIncome int64, totalExpense int64,
	incomeByMonth [12]int64, expenseByMonth [12]int64, topStats []analysisCategoryStat, otherAmount int64) string {
	var builder strings.Builder

	reportDate := fmt.Sprintf("%d-%02d-%02d", now.Year(), int(now.Month()), now.Day())
	builder.WriteString(fmt.Sprintf("统计范围：%d年1月1日 至 %s\n", year, reportDate))
	builder.WriteString(fmt.Sprintf("总收入：%s\n", formatAnalysisMoney(totalIncome)))
	builder.WriteString(fmt.Sprintf("总支出：%s\n", formatAnalysisMoney(totalExpense)))

	if totalIncome > 0 {
		rate := float64(totalIncome-totalExpense) / float64(totalIncome) * 100
		builder.WriteString(fmt.Sprintf("储蓄率：%.1f%%\n", rate))
	}

	activeMonths := 0
	var totalExpenseForAvg int64

	for i := 0; i < 12; i++ {
		if incomeByMonth[i] > 0 || expenseByMonth[i] > 0 {
			activeMonths++
			totalExpenseForAvg += expenseByMonth[i]
		}
	}

	if activeMonths > 0 {
		builder.WriteString(fmt.Sprintf("月均支出：%s\n", formatAnalysisMoney(totalExpenseForAvg/int64(activeMonths))))
	}

	builder.WriteString("月度收入：")
	writeMonthlyAmounts(&builder, incomeByMonth)
	builder.WriteString("\n月度支出：")
	writeMonthlyAmounts(&builder, expenseByMonth)
	builder.WriteString("\n")

	if len(topStats) > 0 {
		builder.WriteString("支出前分类：")

		for i, stat := range topStats {
			if i > 0 {
				builder.WriteString("，")
			}

			ratio := 0.0
			if totalExpense > 0 {
				ratio = float64(stat.Amount) / float64(totalExpense) * 100
			}

			builder.WriteString(fmt.Sprintf("%s %s (%.1f%%)", stat.Name, formatAnalysisMoney(stat.Amount), ratio))
		}

		if otherAmount > 0 && totalExpense > 0 {
			builder.WriteString(fmt.Sprintf("，其他 %s (%.1f%%)", formatAnalysisMoney(otherAmount), float64(otherAmount)/float64(totalExpense)*100))
		}

		builder.WriteString("\n")
	}

	peakMonth := -1
	var peakExpense int64

	for i := 0; i < 12; i++ {
		if expenseByMonth[i] > peakExpense {
			peakExpense = expenseByMonth[i]
			peakMonth = i
		}
	}

	if peakMonth >= 0 && activeMonths > 0 {
		avg := totalExpenseForAvg / int64(activeMonths)

		if avg > 0 {
			builder.WriteString(fmt.Sprintf("支出峰值月：%d月 %s（比月均高 %.1f%%）\n", peakMonth+1, formatAnalysisMoney(peakExpense), (float64(peakExpense)/float64(avg)-1)*100))
		}
	}

	return builder.String()
}

func writeMonthlyAmounts(builder *strings.Builder, amounts [12]int64) {
	first := true

	for i := 0; i < 12; i++ {
		if amounts[i] <= 0 {
			continue
		}

		if !first {
			builder.WriteString("，")
		}

		first = false
		builder.WriteString(fmt.Sprintf("%d月 %s", i+1, formatAnalysisMoney(amounts[i])))
	}

	if first {
		builder.WriteString("无")
	}
}

func formatAnalysisMoney(cents int64) string {
	if cents < 0 {
		cents = -cents
	}

	return fmt.Sprintf("¥%.2f", float64(cents)/100.0)
}

func parseAnalysisReportContent(content string) (string, []string, []string, error) {
	text := strings.TrimSpace(content)

	if strings.HasPrefix(text, "```") {
		if idx := strings.Index(text, "\n"); idx >= 0 {
			text = text[idx+1:]
		} else {
			text = strings.TrimPrefix(text, "```")
		}

		text = strings.TrimSuffix(strings.TrimSpace(text), "```")
	}

	start := strings.Index(text, "{")
	end := strings.LastIndex(text, "}")

	if start < 0 || end <= start {
		return "", nil, nil, fmt.Errorf("no json object found in response")
	}

	var parsed struct {
		Summary    string   `json:"summary"`
		Highlights []string `json:"highlights"`
		Tips       []string `json:"tips"`
	}

	if err := json.Unmarshal([]byte(text[start:end+1]), &parsed); err != nil {
		return "", nil, nil, err
	}

	summary := strings.TrimSpace(parsed.Summary)

	if summary == "" {
		return "", nil, nil, fmt.Errorf("empty summary in response")
	}

	return summary, cleanAnalysisList(parsed.Highlights, 4), cleanAnalysisList(parsed.Tips, 4), nil
}

func cleanAnalysisList(items []string, max int) []string {
	result := make([]string, 0, len(items))

	for _, item := range items {
		trimmed := strings.TrimSpace(item)

		if trimmed == "" {
			continue
		}

		result = append(result, trimmed)

		if len(result) >= max {
			break
		}
	}

	return result
}

func analysisReportModelName(config *settings.Config) string {
	llmConfig := config.AIRecognitionTaskLLMConfig

	if llmConfig == nil {
		return ""
	}

	modelId := ""

	switch llmConfig.LLMProvider {
	case settings.OllamaLLMProvider:
		modelId = llmConfig.OllamaModelID
	case settings.OpenAICompatibleLLMProvider:
		modelId = llmConfig.OpenAICompatibleModelID
	case settings.OpenAILLMProvider:
		modelId = llmConfig.OpenAIModelID
	case settings.AnthropicLLMProvider:
		modelId = llmConfig.AnthropicModelID
	case settings.AnthropicCompatibleLLMProvider:
		modelId = llmConfig.AnthropicCompatibleModelID
	case settings.OpenRouterLLMProvider:
		modelId = llmConfig.OpenRouterModelID
	case settings.LMStudioLLMProvider:
		modelId = llmConfig.LMStudioModelID
	case settings.GoogleAILLMProvider:
		modelId = llmConfig.GoogleAIModelID
	}

	if modelId == "" {
		return llmConfig.LLMProvider
	}

	return modelId
}
