package api

import (
	"bytes"
	"encoding/json"
	"io"
	"strings"
	"time"

	"github.com/mayswind/ezbookkeeping/pkg/core"
	"github.com/mayswind/ezbookkeeping/pkg/errs"
	"github.com/mayswind/ezbookkeeping/pkg/llm"
	"github.com/mayswind/ezbookkeeping/pkg/llm/data"
	"github.com/mayswind/ezbookkeeping/pkg/log"
	"github.com/mayswind/ezbookkeeping/pkg/models"
	"github.com/mayswind/ezbookkeeping/pkg/services"
	"github.com/mayswind/ezbookkeeping/pkg/settings"
	"github.com/mayswind/ezbookkeeping/pkg/templates"
	"github.com/mayswind/ezbookkeeping/pkg/utils"
)

// LargeLanguageModelsApi represents large language models api
type LargeLanguageModelsApi struct {
	ApiUsingConfig
	transactionCategories *services.TransactionCategoryService
	transactionTags       *services.TransactionTagService
	accounts              *services.AccountService
	users                 *services.UserService
}

// Initialize a large language models api singleton instance
var (
	LargeLanguageModels = &LargeLanguageModelsApi{
		ApiUsingConfig: ApiUsingConfig{
			container: settings.Container,
		},
		transactionCategories: services.TransactionCategories,
		transactionTags:       services.TransactionTags,
		accounts:              services.Accounts,
		users:                 services.Users,
	}
)

// transactionParseContext contains the user's accounts, categories and tags for parsing transactions from llm responses
type transactionParseContext struct {
	accountMap            map[string]*models.Account
	expenseCategoryMap    map[string]*models.TransactionCategory
	incomeCategoryMap     map[string]*models.TransactionCategory
	transferCategoryMap   map[string]*models.TransactionCategory
	tagMap                map[string]*models.TransactionTag
	expenseCategoryNames  []string
	incomeCategoryNames   []string
	transferCategoryNames []string
	accountNames          []string
	tagNames              []string
}

func (a *LargeLanguageModelsApi) getTransactionParseContext(c *core.WebContext, uid int64) (*transactionParseContext, *errs.Error) {
	accounts, err := a.accounts.GetAllAccountsByUid(c, uid)

	if err != nil {
		log.Errorf(c, "[large_language_models.getTransactionParseContext] failed to get all accounts for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.Or(err, errs.ErrOperationFailed)
	}

	context := &transactionParseContext{
		accountMap: a.accounts.GetVisibleAccountNameMapByList(accounts),
	}

	for i := 0; i < len(accounts); i++ {
		if accounts[i].Hidden || accounts[i].Type == models.ACCOUNT_TYPE_MULTI_SUB_ACCOUNTS {
			continue
		}

		context.accountNames = append(context.accountNames, accounts[i].Name)
	}

	categories, err := a.transactionCategories.GetAllCategoriesByUid(c, uid, 0, -1)

	if err != nil {
		log.Errorf(c, "[large_language_models.getTransactionParseContext] failed to get categories for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.Or(err, errs.ErrOperationFailed)
	}

	context.expenseCategoryMap = make(map[string]*models.TransactionCategory)
	context.incomeCategoryMap = make(map[string]*models.TransactionCategory)
	context.transferCategoryMap = make(map[string]*models.TransactionCategory)

	for i := 0; i < len(categories); i++ {
		category := categories[i]

		if category.Hidden || category.ParentCategoryId == models.LevelOneTransactionCategoryParentId {
			continue
		}

		if category.Type == models.CATEGORY_TYPE_INCOME {
			context.incomeCategoryMap[category.Name] = category
			context.incomeCategoryNames = append(context.incomeCategoryNames, category.Name)
		} else if category.Type == models.CATEGORY_TYPE_EXPENSE {
			context.expenseCategoryMap[category.Name] = category
			context.expenseCategoryNames = append(context.expenseCategoryNames, category.Name)
		} else if category.Type == models.CATEGORY_TYPE_TRANSFER {
			context.transferCategoryMap[category.Name] = category
			context.transferCategoryNames = append(context.transferCategoryNames, category.Name)
		}
	}

	tags, err := a.transactionTags.GetAllTagsByUid(c, uid)

	if err != nil {
		log.Errorf(c, "[large_language_models.getTransactionParseContext] failed to get tags for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.Or(err, errs.ErrOperationFailed)
	}

	context.tagMap = a.transactionTags.GetVisibleTagNameMapByList(tags)

	for i := 0; i < len(tags); i++ {
		if tags[i].Hidden {
			continue
		}

		context.tagNames = append(context.tagNames, tags[i].Name)
	}

	return context, nil
}

func (a *LargeLanguageModelsApi) renderTransactionParseSystemPrompt(c *core.WebContext, uid int64, clientTimezone *time.Location, templateName templates.KnownTemplate, context *transactionParseContext) (string, *errs.Error) {
	systemPrompt, err := templates.GetTemplate(templateName)

	if err != nil {
		log.Errorf(c, "[large_language_models.renderTransactionParseSystemPrompt] failed to get system prompt template for user \"uid:%d\", because %s", uid, err.Error())
		return "", errs.Or(err, errs.ErrOperationFailed)
	}

	systemPromptParams := map[string]any{
		"CurrentDateTime":          utils.FormatUnixTimeToLongDateTime(time.Now().Unix(), clientTimezone),
		"AllExpenseCategoryNames":  strings.Join(context.expenseCategoryNames, "\n"),
		"AllIncomeCategoryNames":   strings.Join(context.incomeCategoryNames, "\n"),
		"AllTransferCategoryNames": strings.Join(context.transferCategoryNames, "\n"),
		"AllAccountNames":          strings.Join(context.accountNames, "\n"),
		"AllTagNames":              strings.Join(context.tagNames, "\n"),
	}

	var bodyBuffer bytes.Buffer
	err = systemPrompt.Execute(&bodyBuffer, systemPromptParams)

	if err != nil {
		log.Errorf(c, "[large_language_models.renderTransactionParseSystemPrompt] failed to get final system prompt from template for user \"uid:%d\", because %s", uid, err.Error())
		return "", errs.Or(err, errs.ErrOperationFailed)
	}

	return strings.ReplaceAll(bodyBuffer.String(), "\r\n", "\n"), nil
}

// extractJsonPayload returns the JSON payload contained in the llm response content.
//
// Models occasionally wrap the payload in a markdown code fence or add a sentence before or after
// it, even when the prompt asks for JSON only. Cutting the payload out keeps the parser working
// without a second round trip to the model.
func extractJsonPayload(content string) string {
	trimmed := strings.TrimSpace(content)

	if strings.HasPrefix(trimmed, "```") {
		if idx := strings.IndexByte(trimmed, '\n'); idx >= 0 {
			trimmed = strings.TrimSpace(trimmed[idx+1:])
		} else {
			trimmed = strings.TrimPrefix(trimmed, "```json")
			trimmed = strings.TrimSpace(strings.TrimPrefix(trimmed, "```"))
		}

		if strings.HasSuffix(trimmed, "```") {
			trimmed = strings.TrimSpace(strings.TrimSuffix(trimmed, "```"))
		}
	}

	if strings.HasPrefix(trimmed, "[") || strings.HasPrefix(trimmed, "{") {
		return trimmed
	}

	start := strings.IndexAny(trimmed, "[{")

	if start < 0 {
		return trimmed
	}

	closingChar := byte('}')

	if trimmed[start] == '[' {
		closingChar = ']'
	}

	end := strings.LastIndexByte(trimmed, closingChar)

	if end <= start {
		return trimmed
	}

	return trimmed[start : end+1]
}

// mergeRecognizedSingleOrderResults repairs a model response which splits one order detail
// page into product/fee transactions. An explicit single_order marker is authoritative;
// otherwise require fee lines and a shared time/account to avoid merging independent orders.
func mergeRecognizedSingleOrderResults(results []*models.RecognizedReceiptImageResult) ([]*models.RecognizedReceiptImageResult, bool) {
	if len(results) < 2 {
		return results, false
	}

	explicitSingleOrder := false
	sameIdentity := true
	referenceTime := ""
	referenceAccount := ""
	merchant := ""
	orderTotal := ""
	var amountSum int64
	feeLineCount := 0
	deliveryFeeLineCount := 0
	primaryIndex := -1

	for i, result := range results {
		if result == nil || result.Type != "expense" {
			return results, false
		}

		switch strings.ToLower(strings.TrimSpace(result.PageType)) {
		case "order_list":
			return results, false
		case "single_order":
			explicitSingleOrder = true
		}

		resultMerchant := strings.TrimSpace(result.Merchant)

		if resultMerchant != "" {
			if merchant == "" {
				merchant = resultMerchant
			} else if !strings.EqualFold(merchant, resultMerchant) {
				return results, false
			}
		}

		if result.OrderTotal != "" {
			total, err := utils.ParseAmount(result.OrderTotal)

			if err != nil {
				return results, false
			}

			if total < 0 {
				total = -total
			}

			normalizedTotal := utils.FormatAmount(total)

			if orderTotal != "" && orderTotal != normalizedTotal {
				return results, false
			}

			orderTotal = normalizedTotal
		}

		amount, err := utils.ParseAmount(result.Amount)

		if err != nil {
			return results, false
		}

		if amount < 0 {
			amount = -amount
		}

		amountSum += amount

		if i == 0 {
			referenceTime = strings.TrimSpace(result.Time)
			referenceAccount = strings.TrimSpace(result.AccountName)
		} else if referenceTime != strings.TrimSpace(result.Time) || !strings.EqualFold(referenceAccount, strings.TrimSpace(result.AccountName)) {
			sameIdentity = false
		}

		feeKind := recognizedOrderFeeKind(result.Description)

		if feeKind != "" {
			feeLineCount++

			if feeKind == "delivery" {
				deliveryFeeLineCount++
			}
		} else if primaryIndex < 0 {
			primaryIndex = i
		}
	}

	// The heuristic path is deliberately strict. In particular, multiple delivery
	// fee lines usually indicate separate orders rather than one itemized receipt.
	if !explicitSingleOrder && (!sameIdentity || primaryIndex < 0 || feeLineCount == 0 || deliveryFeeLineCount > 1) {
		return results, false
	}

	if primaryIndex < 0 {
		return results, false
	}

	merged := *results[primaryIndex]
	merged.Amount = orderTotal

	if merged.Amount == "" {
		merged.Amount = utils.FormatAmount(amountSum)
	}

	if merchant != "" && strings.TrimSpace(merged.Description) == "" {
		// 兜底：主商品行没有 description 时才用商店名补位。
		// 优先保留商品明细（"买了什么"），商店名仅作兜底，避免识图结果只剩商店名、丢失商品名。
		merged.Description = merchant
	}

	merged.PageType = "single_order"
	merged.OrderTotal = orderTotal
	merged.TagNames = mergeRecognizedResultTagNames(results)

	return []*models.RecognizedReceiptImageResult{&merged}, true
}

// recognizedOrderFeeKind identifies standalone fee rows on itemized order details.
func recognizedOrderFeeKind(description string) string {
	normalized := strings.ToLower(strings.Join(strings.Fields(description), ""))

	for _, keyword := range []string{"配送费", "外送费", "送餐费", "跑腿费", "deliveryfee", "deliverycharge", "shippingfee", "shippingcharge"} {
		if strings.Contains(normalized, keyword) {
			return "delivery"
		}
	}

	for _, keyword := range []string{"打包费", "包装费", "餐盒费", "餐具费", "packingfee", "packagingfee"} {
		if strings.Contains(normalized, keyword) {
			return "packing"
		}
	}

	for _, keyword := range []string{"服务费", "servicefee"} {
		if strings.Contains(normalized, keyword) {
			return "service"
		}
	}

	return ""
}

func mergeRecognizedResultTagNames(results []*models.RecognizedReceiptImageResult) []string {
	tagNames := make([]string, 0, 10)
	seen := make(map[string]bool)

	for _, result := range results {
		for _, tagName := range result.TagNames {
			tagName = strings.TrimSpace(tagName)

			if tagName == "" || seen[tagName] {
				continue
			}

			seen[tagName] = true
			tagNames = append(tagNames, tagName)

			if len(tagNames) == 10 {
				return tagNames
			}
		}
	}

	return tagNames
}

// parseRecognizedTransactionsContent parses the llm response content into recognized transaction responses
func (a *LargeLanguageModelsApi) parseRecognizedTransactionsContent(c *core.WebContext, uid int64, clientTimezone *time.Location, content string, context *transactionParseContext) ([]*models.RecognizedReceiptImageResponse, *errs.Error) {
	trimmedContent := extractJsonPayload(content)

	// Try parsing as array first (new format)
	if strings.HasPrefix(trimmedContent, "[") {
		var results []*models.RecognizedReceiptImageResult

		if err := json.Unmarshal([]byte(trimmedContent), &results); err != nil {
			log.Errorf(c, "[large_language_models.parseRecognizedTransactionsContent] failed to unmarshal recognized results array from llm response \"%s\" for user \"uid:%d\", because %s", content, uid, err.Error())
			return nil, errs.Or(err, errs.ErrOperationFailed)
		}

		if len(results) == 0 {
			return nil, errs.ErrNoTransactionInformationInImage
		}

		normalizedResults, merged := mergeRecognizedSingleOrderResults(results)

		if merged {
			log.Infof(c, "[large_language_models.parseRecognizedTransactionsContent] merged %d recognized detail rows into one order transaction for user \"uid:%d\"", len(results), uid)
			results = normalizedResults
		}

		responses := make([]*models.RecognizedReceiptImageResponse, 0, len(results))

		for _, result := range results {
			response, parseErr := a.parseRecognizedReceiptImageResponse(c, uid, clientTimezone, result, context.accountMap, context.expenseCategoryMap, context.incomeCategoryMap, context.transferCategoryMap, context.tagMap)

			if parseErr != nil {
				log.Warnf(c, "[large_language_models.parseRecognizedTransactionsContent] failed to parse one of the recognized results for user \"uid:%d\", skipping: %s", uid, parseErr.Error())
				continue
			}

			responses = append(responses, response)
		}

		if len(responses) == 0 {
			return nil, errs.ErrNoTransactionInformationInImage
		}

		return responses, nil
	}

	// Fallback: parse as single object (backward compatibility)
	var result *models.RecognizedReceiptImageResult

	if err := json.Unmarshal([]byte(trimmedContent), &result); err != nil {
		log.Errorf(c, "[large_language_models.parseRecognizedTransactionsContent] failed to unmarshal recognized result from llm response \"%s\" for user \"uid:%d\", because %s", content, uid, err.Error())
		return nil, errs.Or(err, errs.ErrOperationFailed)
	}

	response, parseErr := a.parseRecognizedReceiptImageResponse(c, uid, clientTimezone, result, context.accountMap, context.expenseCategoryMap, context.incomeCategoryMap, context.transferCategoryMap, context.tagMap)

	if parseErr != nil {
		return nil, parseErr
	}

	return []*models.RecognizedReceiptImageResponse{response}, nil
}

// RecognizeReceiptImageHandler returns the recognized receipt image result
func (a *LargeLanguageModelsApi) RecognizeReceiptImageHandler(c *core.WebContext) (any, *errs.Error) {
	if a.CurrentConfig().ReceiptImageRecognitionLLMConfig == nil || a.CurrentConfig().ReceiptImageRecognitionLLMConfig.LLMProvider == "" || !a.CurrentConfig().TransactionFromAIImageRecognition {
		return nil, errs.ErrLargeLanguageModelProviderNotEnabled
	}

	clientTimezone, err := c.GetClientTimezone()

	if err != nil {
		log.Warnf(c, "[large_language_models.RecognizeReceiptImageHandler] cannot get client timezone, because %s", err.Error())
		return nil, errs.ErrClientTimezoneOffsetInvalid
	}

	uid := c.GetCurrentUid()
	user, err := a.users.GetUserById(c, uid)

	if err != nil {
		if !errs.IsCustomError(err) {
			log.Warnf(c, "[large_language_models.RecognizeReceiptImageHandler] failed to get user for user \"uid:%d\", because %s", uid, err.Error())
		}

		return false, errs.ErrUserNotFound
	}

	if user.FeatureRestriction.Contains(core.USER_FEATURE_RESTRICTION_TYPE_CREATE_TRANSACTION_FROM_AI_IMAGE_RECOGNITION) {
		return false, errs.ErrNotPermittedToPerformThisAction
	}

	form, err := c.MultipartForm()

	if err != nil {
		log.Errorf(c, "[large_language_models.RecognizeReceiptImageHandler] failed to get multi-part form data for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrParameterInvalid
	}

	imageFiles := form.File["image"]

	if len(imageFiles) < 1 {
		log.Warnf(c, "[large_language_models.RecognizeReceiptImageHandler] there is no image in request for user \"uid:%d\"", uid)
		return nil, errs.ErrNoAIRecognitionImage
	}

	if imageFiles[0].Size < 1 {
		log.Warnf(c, "[large_language_models.RecognizeReceiptImageHandler] the size of image in request is zero for user \"uid:%d\"", uid)
		return nil, errs.ErrAIRecognitionImageIsEmpty
	}

	if imageFiles[0].Size > int64(a.CurrentConfig().MaxAIRecognitionPictureFileSize) {
		log.Warnf(c, "[large_language_models.RecognizeReceiptImageHandler] the upload file size \"%d\" exceeds the maximum size \"%d\" of image for user \"uid:%d\"", imageFiles[0].Size, a.CurrentConfig().MaxAIRecognitionPictureFileSize, uid)
		return nil, errs.ErrExceedMaxAIRecognitionImageFileSize
	}

	fileExtension := utils.GetFileNameExtension(imageFiles[0].Filename)
	contentType := utils.GetImageContentType(fileExtension)

	if contentType == "" {
		log.Warnf(c, "[large_language_models.RecognizeReceiptImageHandler] the file extension \"%s\" of image in request is not supported for user \"uid:%d\"", fileExtension, uid)
		return nil, errs.ErrImageTypeNotSupported
	}

	imageFile, err := imageFiles[0].Open()

	if err != nil {
		log.Errorf(c, "[large_language_models.RecognizeReceiptImageHandler] failed to get image file from request for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	defer imageFile.Close()

	imageData, err := io.ReadAll(imageFile)

	if err != nil {
		log.Errorf(c, "[large_language_models.RecognizeReceiptImageHandler] failed to read image file from request for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	context, parseContextErr := a.getTransactionParseContext(c, uid)

	if parseContextErr != nil {
		return nil, parseContextErr
	}

	systemPrompt, promptErr := a.renderTransactionParseSystemPrompt(c, uid, clientTimezone, templates.SYSTEM_PROMPT_RECEIPT_IMAGE_RECOGNITION, context)

	if promptErr != nil {
		return nil, promptErr
	}

	llmRequest := &data.LargeLanguageModelRequest{
		Stream:                false,
		SystemPrompt:          systemPrompt,
		UserPrompt:            imageData,
		UserPromptType:        data.LARGE_LANGUAGE_MODEL_REQUEST_PROMPT_TYPE_IMAGE_URL,
		UserPromptContentType: contentType,
	}

	llmResponse, err := llm.Container.GetJsonResponseByReceiptImageRecognitionModel(c, c.GetCurrentUid(), a.CurrentConfig(), llmRequest)

	if err != nil {
		log.Errorf(c, "[large_language_models.RecognizeReceiptImageHandler] failed to get llm response user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.Or(err, errs.ErrOperationFailed)
	}

	if llmResponse == nil || len(llmResponse.Content) == 0 || strings.HasPrefix(llmResponse.Content, "{}") {
		return nil, errs.ErrNoTransactionInformationInImage
	}

	return a.parseRecognizedTransactionsContent(c, uid, clientTimezone, llmResponse.Content, context)
}

func (a *LargeLanguageModelsApi) parseRecognizedReceiptImageResponse(c *core.WebContext, uid int64, clientTimezone *time.Location, recognizedResult *models.RecognizedReceiptImageResult, accountMap map[string]*models.Account, expenseCategoryMap map[string]*models.TransactionCategory, incomeCategoryMap map[string]*models.TransactionCategory, transferCategoryMap map[string]*models.TransactionCategory, tagMap map[string]*models.TransactionTag) (*models.RecognizedReceiptImageResponse, *errs.Error) {
	recognizedReceiptImageResponse := &models.RecognizedReceiptImageResponse{
		Type: models.TRANSACTION_TYPE_EXPENSE,
	}

	if recognizedResult == nil {
		log.Errorf(c, "[large_language_models.parseRecognizedReceiptImageResponse] recoginzed result is null")
		return nil, errs.ErrNoTransactionInformationInImage
	}

	if recognizedResult.Type == "income" {
		recognizedReceiptImageResponse.Type = models.TRANSACTION_TYPE_INCOME

		if len(recognizedResult.CategoryName) > 0 {
			if category := matchCategoryByName(c, uid, recognizedResult.CategoryName, incomeCategoryMap); category != nil {
				recognizedReceiptImageResponse.CategoryId = category.CategoryId
			}
		}
	} else if recognizedResult.Type == "expense" {
		recognizedReceiptImageResponse.Type = models.TRANSACTION_TYPE_EXPENSE

		if len(recognizedResult.CategoryName) > 0 {
			if category := matchCategoryByName(c, uid, recognizedResult.CategoryName, expenseCategoryMap); category != nil {
				recognizedReceiptImageResponse.CategoryId = category.CategoryId
			}
		}
	} else if recognizedResult.Type == "transfer" {
		recognizedReceiptImageResponse.Type = models.TRANSACTION_TYPE_TRANSFER

		if len(recognizedResult.CategoryName) > 0 {
			if category := matchCategoryByName(c, uid, recognizedResult.CategoryName, transferCategoryMap); category != nil {
				recognizedReceiptImageResponse.CategoryId = category.CategoryId
			}
		}
	} else if len(recognizedResult.Type) == 0 {
		return nil, errs.ErrNoTransactionInformationInImage
	} else {
		log.Errorf(c, "[large_language_models.parseRecognizedReceiptImageResponse] recoginzed transaction type \"%s\" is invalid", recognizedResult.Type)
		return nil, errs.ErrOperationFailed
	}

	if len(recognizedResult.Time) > 0 {
		longDateTime := a.getLongDateTime(recognizedResult.Time)
		timestamp, err := utils.ParseFromLongDateTimeInTimeZone(longDateTime, clientTimezone)

		if err != nil {
			log.Warnf(c, "[large_language_models.parseRecognizedReceiptImageResponse] recoginzed time \"%s\" is invalid", recognizedResult.Time)
		} else {
			recognizedReceiptImageResponse.Time = timestamp.Unix()
		}
	}

	if len(recognizedResult.Amount) > 0 {
		amount, err := utils.ParseAmount(recognizedResult.Amount)

		if err != nil {
			log.Errorf(c, "[large_language_models.parseRecognizedReceiptImageResponse] recoginzed amount \"%s\" is invalid", recognizedResult.Amount)
			return nil, errs.ErrOperationFailed
		}

		// 防御：模型可能把账单截图上的负号（如支付宝"-139.92"）带进 amount，
		// 金额恒为正数，方向由 type 表达，负数一律取绝对值
		if amount < 0 {
			log.Warnf(c, "[large_language_models.parseRecognizedReceiptImageResponse] recognized amount \"%s\" is negative, using its absolute value", recognizedResult.Amount)
			amount = -amount
		}

		recognizedReceiptImageResponse.SourceAmount = amount

		if recognizedReceiptImageResponse.Type == models.TRANSACTION_TYPE_TRANSFER && len(recognizedResult.DestinationAmount) > 0 {
			destinationAmount, err := utils.ParseAmount(recognizedResult.DestinationAmount)

			if err != nil {
				log.Errorf(c, "[large_language_models.parseRecognizedReceiptImageResponse] recoginzed destination amount \"%s\" is invalid", recognizedResult.DestinationAmount)
				return nil, errs.ErrOperationFailed
			}

			if destinationAmount < 0 {
				destinationAmount = -destinationAmount
			}

			recognizedReceiptImageResponse.DestinationAmount = destinationAmount
		}
	}

	if len(recognizedResult.AccountName) > 0 {
		account := matchAccountByName(c, uid, recognizedResult.AccountName, accountMap)

		if account != nil {
			recognizedReceiptImageResponse.SourceAccountId = account.AccountId
		}
	}

	if len(recognizedResult.DestinationAccountName) > 0 {
		account := matchAccountByName(c, uid, recognizedResult.DestinationAccountName, accountMap)

		if account != nil {
			recognizedReceiptImageResponse.DestinationAccountId = account.AccountId
		}
	}

	if len(recognizedResult.TagNames) > 0 {
		tagIds := make([]string, 0, len(recognizedResult.TagNames))
		var nextDisplayOrder int32 = 0
		var maxOrderFetched bool = false

		for i := 0; i < len(recognizedResult.TagNames); i++ {
			tagName := recognizedResult.TagNames[i]
			tag, exists := tagMap[tagName]

			if exists {
				tagIds = append(tagIds, utils.Int64ToString(tag.TagId))
				continue
			}

			if !maxOrderFetched {
				maxOrder, err := a.transactionTags.GetMaxDisplayOrder(c, uid, 0)

				if err != nil {
					log.Warnf(c, "[large_language_models.parseRecognizedReceiptImageResponse] failed to get max display order for user \"uid:%d\", because %s", uid, err.Error())
				} else {
					nextDisplayOrder = maxOrder
				}

				maxOrderFetched = true
			}

			nextDisplayOrder++

			newTag := &models.TransactionTag{
				Uid:          uid,
				Name:         tagName,
				TagGroupId:   0,
				DisplayOrder: nextDisplayOrder,
			}

			err := a.transactionTags.CreateTag(c, newTag)

			if err != nil {
				log.Warnf(c, "[large_language_models.parseRecognizedReceiptImageResponse] failed to auto-create tag \"%s\" for user \"uid:%d\", because %s", tagName, uid, err.Error())
				continue
			}

			tagMap[tagName] = newTag
			tagIds = append(tagIds, utils.Int64ToString(newTag.TagId))
		}

		recognizedReceiptImageResponse.TagIds = tagIds
	}

	if len(recognizedResult.Description) > 0 {
		recognizedReceiptImageResponse.Comment = recognizedResult.Description
	}

	return recognizedReceiptImageResponse, nil
}

func (a *LargeLanguageModelsApi) getLongDateTime(dateTime string) string {
	if utils.IsValidLongDateTimeFormat(dateTime) {
		return dateTime
	}

	if utils.IsValidLongDateTimeWithoutSecondFormat(dateTime) {
		return dateTime + ":00"
	}

	if utils.IsValidLongDateFormat(dateTime) {
		return dateTime + " 00:00:00"
	}

	return dateTime
}

// paymentChannelKeywordGroups contains synonyms of common payment channels used on
// receipts and order screenshots (e.g. "微信支付"/"余额宝"), so that channel names
// can still be matched to the user's own account names (e.g. "微信零钱"/"支付宝")
var paymentChannelKeywordGroups = [][]string{
	{"微信", "零钱", "零钱通", "wechat"},
	{"支付宝", "花呗", "余额宝", "alipay"},
	{"云闪付", "闪付", "unionpay"},
	{"现金", "cash"},
}

// matchAccountByName resolves an LLM-recognized account name into one of the user's
// accounts. Receipts often carry channel names such as "微信支付" or "招商银行" that
// differ from the user's own account names (e.g. "微信零钱"/"招行卡"), and the previous
// exact-match-only logic silently left the payment account empty in those cases.
// Strategies, in order:
//  1. exact name match
//  2. payment channel synonym groups: both names hit the same channel group
//  3. longest common substring (>= 2 runes), unique best candidate wins
// matchCategoryByName matches the recognized category name against the user's
// category map: exact match first, then longest-common-substring fuzzy match
// (strictly unique winner, >=2 runes). LLM outputs often differ slightly from
// the user's configured names (e.g. "交通出行" vs "出行"); an exact-only match
// leaves the category id empty and clients then fall back to the first category,
// which caused obvious misclassification (gas station receipt -> food category).
func matchCategoryByName(c *core.WebContext, uid int64, name string, categoryMap map[string]*models.TransactionCategory) *models.TransactionCategory {
	if category, exists := categoryMap[name]; exists {
		return category
	}

	lowerName := strings.ToLower(name)

	var best *models.TransactionCategory
	bestScore := 0
	secondScore := 0

	for _, category := range categoryMap {
		score := longestCommonSubstringLength(lowerName, strings.ToLower(category.Name))

		if score > bestScore {
			secondScore = bestScore
			bestScore = score
			best = category
		} else if score > secondScore {
			secondScore = score
		}
	}

	if best != nil && bestScore >= 2 && bestScore > secondScore {
		log.Infof(c, "[large_language_models.matchCategoryByName] category name \"%s\" fuzzy matched to category \"%s\" for user \"uid:%d\"", name, best.Name, uid)
		return best
	}

	log.Infof(c, "[large_language_models.matchCategoryByName] category name \"%s\" cannot be matched to any user category, leaving it empty for user \"uid:%d\"", name, uid)
	return nil
}

func matchAccountByName(c *core.WebContext, uid int64, name string, accountMap map[string]*models.Account) *models.Account {
	if account, exists := accountMap[name]; exists {
		return account
	}

	if account := matchAccountByChannelKeywords(name, accountMap); account != nil {
		log.Infof(c, "[large_language_models.matchAccountByName] account name \"%s\" fuzzy matched to account \"%s\" by channel keywords for user \"uid:%d\"", name, account.Name, uid)
		return account
	}

	if account := matchAccountByCommonSubstring(name, accountMap); account != nil {
		log.Infof(c, "[large_language_models.matchAccountByName] account name \"%s\" fuzzy matched to account \"%s\" by common substring for user \"uid:%d\"", name, account.Name, uid)
		return account
	}

	log.Infof(c, "[large_language_models.matchAccountByName] account name \"%s\" cannot be matched to any user account, leaving it empty for user \"uid:%d\"", name, uid)
	return nil
}

// matchAccountByChannelKeywords matches when the recognized name and exactly one
// account name contain synonyms from the same payment channel group
func matchAccountByChannelKeywords(name string, accountMap map[string]*models.Account) *models.Account {
	lowerName := strings.ToLower(name)
	nameGroup := -1

	for i, keywords := range paymentChannelKeywordGroups {
		if containsAny(lowerName, keywords) {
			nameGroup = i
			break
		}
	}

	if nameGroup < 0 {
		return nil
	}

	var matched *models.Account

	for _, account := range accountMap {
		lowerAccountName := strings.ToLower(account.Name)

		if containsAny(lowerAccountName, paymentChannelKeywordGroups[nameGroup]) {
			if matched != nil {
				return nil // multiple candidates in the same channel, too ambiguous
			}

			matched = account
		}
	}

	return matched
}

// matchAccountByCommonSubstring picks the account sharing the longest common
// substring (at least 2 runes) with the recognized name, only when the best
// candidate is strictly unique (e.g. "招商银行" vs "招商银行储蓄卡")
func matchAccountByCommonSubstring(name string, accountMap map[string]*models.Account) *models.Account {
	lowerName := strings.ToLower(name)

	var best *models.Account
	bestScore := 0
	secondScore := 0

	for _, account := range accountMap {
		score := longestCommonSubstringLength(lowerName, strings.ToLower(account.Name))

		if score > bestScore {
			secondScore = bestScore
			bestScore = score
			best = account
		} else if score > secondScore {
			secondScore = score
		}
	}

	if best != nil && bestScore >= 2 && bestScore > secondScore {
		return best
	}

	return nil
}

func containsAny(text string, keywords []string) bool {
	for i := 0; i < len(keywords); i++ {
		if strings.Contains(text, keywords[i]) {
			return true
		}
	}

	return false
}

func longestCommonSubstringLength(a, b string) int {
	aRunes := []rune(a)
	bRunes := []rune(b)

	if len(aRunes) == 0 || len(bRunes) == 0 {
		return 0
	}

	prev := make([]int, len(bRunes)+1)
	current := make([]int, len(bRunes)+1)
	maxLength := 0

	for i := 1; i <= len(aRunes); i++ {
		for j := 1; j <= len(bRunes); j++ {
			if aRunes[i-1] == bRunes[j-1] {
				current[j] = prev[j-1] + 1

				if current[j] > maxLength {
					maxLength = current[j]
				}
			} else {
				current[j] = 0
			}
		}

		prev, current = current, prev

		for j := 0; j <= len(bRunes); j++ {
			current[j] = 0
		}
	}

	return maxLength
}
